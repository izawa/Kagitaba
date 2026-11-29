package keychain

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/md5"
	"crypto/pbkdf2"
	"crypto/sha1"
	"encoding/base64"
	"encoding/json"
	"errors"
	"sort"
	"strconv"
	"strings"
)

var errKey = errors.New("鍵を検証できません。パスワードと鍵ファイルを確認してください")

// 固定コードだけを返し、入力値や JSON パーサーのエラーを表示しない。
type keyProblem string

func (p keyProblem) Error() string { return "鍵一覧を確認してください (" + string(p) + ")" }

func decodeCiphertext(s string) ([]byte, error) {
	return base64.StdEncoding.DecodeString(strings.TrimRight(s, "\x00\r\n"))
}

type keyring struct {
	keys   map[string][]byte
	levels map[string]string
	issues int
}

func (k *keyring) clear() {
	for _, key := range k.keys {
		clear(key)
	}
}

func unwrap(data, key, iv []byte) ([]byte, error) {
	if len(data) == 0 || len(data)%aes.BlockSize != 0 {
		return nil, errKey
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errKey
	}
	out := make([]byte, len(data))
	cipher.NewCBCDecrypter(block, iv).CryptBlocks(out, data)
	n := int(out[len(out)-1])
	if n < 1 || n > aes.BlockSize || !bytes.Equal(out[len(out)-n:], bytes.Repeat([]byte{byte(n)}, n)) {
		clear(out)
		return nil, errKey
	}
	return out[:len(out)-n], nil
}

func splitSalt(data []byte) (salt, body []byte, err error) {
	if !bytes.HasPrefix(data, []byte("Salted__")) {
		return nil, data, nil
	}
	if len(data) < 16 {
		return nil, nil, errKey
	}
	return data[8:16], data[16:], nil
}

// 旧形式を読むための OpenSSL 互換の鍵導出。新しいアーカイブには使わない。
func decryptBody(data, secret []byte) ([]byte, error) {
	salt, body, err := splitSalt(data)
	if err != nil || len(secret) == 0 {
		return nil, errKey
	}
	hash := md5.New()
	hash.Write(secret)
	hash.Write(salt)
	key := hash.Sum(nil)
	defer clear(key)
	iv := make([]byte, aes.BlockSize)
	defer clear(iv)
	if salt != nil {
		hash.Reset()
		hash.Write(key)
		hash.Write(secret)
		hash.Write(salt)
		iv = hash.Sum(iv[:0])
	}
	return unwrap(body, key, iv)
}

type keyEntry struct {
	Identifier       string
	Data, Validation string
	Iterations       json.RawMessage
}

func (spec keySpec) unlock(password []byte) ([]byte, error) {
	salt, body, err := splitSalt(spec.data)
	if err != nil {
		return nil, errKey
	}
	if salt == nil {
		salt = make([]byte, 8)
	}
	derived, err := pbkdf2.Key(sha1.New, string(password), salt, spec.rounds, 32)
	if err != nil {
		return nil, errKey
	}
	defer clear(derived)
	key, err := unwrap(body, derived[:16], derived[16:])
	if err != nil {
		return nil, errKey
	}
	plain, err := decryptBody(spec.validation, key)
	defer clear(plain)
	if err == nil && hmac.Equal(plain, key) {
		return key, nil
	}
	clear(key)
	return nil, errKey
}

type keySpec struct {
	data, validation []byte
	rounds           int
}

func (e keyEntry) spec() (keySpec, error) {
	rounds := 1000
	if len(e.Iterations) > 0 && string(e.Iterations) != "null" && string(e.Iterations) != `""` {
		var n json.Number
		if json.Unmarshal(e.Iterations, &n) != nil {
			return keySpec{}, keyProblem("key_iterations_invalid")
		}
		v, err := strconv.Atoi(n.String())
		if err != nil || v < 0 || v > 2_000_000 {
			return keySpec{}, keyProblem("key_iterations_invalid")
		}
		rounds = max(1000, v)
	}
	decode := func(s string) ([]byte, error) {
		b, err := decodeCiphertext(s)
		if err != nil {
			return nil, keyProblem("key_base64_invalid")
		}
		_, body, err := splitSalt(b)
		if err != nil || len(body) == 0 || len(body)%aes.BlockSize != 0 {
			return nil, keyProblem("key_ciphertext_length_invalid")
		}
		return b, nil
	}
	data, err := decode(e.Data)
	if err != nil {
		return keySpec{}, err
	}
	validation, err := decode(e.Validation)
	return keySpec{data, validation, rounds}, err
}

func loadKeys(data, password []byte) (*keyring, error) {
	var obj map[string]json.RawMessage
	var entries []json.RawMessage
	data = bytes.TrimPrefix(data, []byte{0xef, 0xbb, 0xbf})
	if json.Unmarshal(data, &obj) != nil || obj == nil {
		return nil, keyProblem("key_json_invalid")
	}
	if json.Unmarshal(obj["list"], &entries) != nil || len(entries) == 0 || len(entries) > 64 {
		return nil, keyProblem("key_list_invalid")
	}
	ring := &keyring{keys: map[string][]byte{}, levels: map[string]string{}}
	for level, raw := range obj {
		var id string
		if strings.HasPrefix(level, "SL") && json.Unmarshal(raw, &id) == nil {
			ring.levels[level] = id
		}
	}
	if _, present := obj["SL5"]; !present {
		return nil, keyProblem("key_master_reference_missing")
	}
	masterID := ring.levels["SL5"]
	if masterID == "" {
		return nil, keyProblem("key_master_reference_invalid")
	}
	var masterEntryError error
	specs := map[string]keySpec{}
	conflicts := map[string]bool{}
	for _, raw := range entries {
		var e keyEntry
		if json.Unmarshal(raw, &e) != nil || e.Identifier == "" {
			if e.Identifier == masterID {
				masterEntryError = keyProblem("key_master_entry_invalid")
			}
			ring.issues++
			continue
		}
		spec, err := e.spec()
		if err != nil {
			if e.Identifier == masterID {
				masterEntryError = err
			}
			ring.issues++
			continue
		}
		if old, ok := specs[e.Identifier]; ok {
			ring.issues++
			if old.rounds != spec.rounds || !bytes.Equal(old.data, spec.data) || !bytes.Equal(old.validation, spec.validation) {
				conflicts[e.Identifier] = true
			}
			continue
		}
		specs[e.Identifier] = spec
	}
	if conflicts[masterID] {
		return nil, keyProblem("key_master_conflict")
	}
	if _, ok := specs[masterID]; !ok {
		if masterEntryError != nil {
			return nil, masterEntryError
		}
		return nil, keyProblem("key_master_entry_missing")
	}
	budget := 8_000_000
	// マスター鍵を先に検証する。ほかの鍵の成否でマスターパスワードを判定しない。
	ids := []string{masterID}
	for id := range specs {
		if id != masterID {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids[1:])
	for _, id := range ids {
		spec := specs[id]
		if conflicts[id] {
			continue
		}
		if spec.rounds > budget {
			ring.issues++
			continue
		}
		budget -= spec.rounds
		if password == nil {
			continue
		}
		key, err := spec.unlock(password)
		if err != nil {
			if id == masterID {
				return nil, errKey
			}
			ring.issues++
			continue
		}
		ring.keys[id] = key
	}
	for _, id := range ring.levels {
		if _, ok := specs[id]; !ok {
			ring.issues++
		}
	}
	return ring, nil
}
