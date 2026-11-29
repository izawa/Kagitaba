//go:build darwin

package main

/*
#include <stdlib.h>
#include <stdint.h>
*/
import "C"

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"strconv"
	"unsafe"

	"filippo.io/age"
)

const limit = 256 << 20

var invalid = errors.New("invalid input")
var duplicate = errors.New("duplicate member")

// 再符号化するオブジェクトだけで重複キーを調べる。未変更の子は元の JSON 表現で保持する。
func object(raw json.RawMessage) (map[string]json.RawMessage, error) {
	d := json.NewDecoder(bytes.NewReader(raw))
	t, err := d.Token()
	if err != nil || t != json.Delim('{') {
		return nil, invalid
	}
	obj := map[string]json.RawMessage{}
	for d.More() {
		t, err = d.Token()
		key, ok := t.(string)
		if err != nil || !ok {
			return nil, invalid
		}
		if _, found := obj[key]; found {
			return nil, duplicate
		}
		var child json.RawMessage
		if err = d.Decode(&child); err != nil {
			return nil, invalid
		}
		obj[key] = child
	}
	if _, err = d.Token(); err != nil {
		return nil, invalid
	}
	return obj, nil
}

func decrypt(ciphertext, pass []byte) ([]byte, error) {
	id, err := age.NewScryptIdentity(string(pass))
	if err != nil {
		return nil, err
	}
	id.SetMaxWorkFactor(18) // AgileDump の出力設定。任意のヘッダーによる過大なメモリ確保を避ける。
	reader, err := age.Decrypt(bytes.NewReader(ciphertext), id)
	if err != nil {
		return nil, err
	}
	plain, err := io.ReadAll(io.LimitReader(reader, limit+1))
	if err != nil || len(plain) > limit {
		clear(plain)
		return nil, invalid
	}
	return plain, nil
}

func encrypt(plain, pass []byte) ([]byte, error) {
	recipient, err := age.NewScryptRecipient(string(pass))
	if err != nil {
		return nil, err
	}
	var buffer bytes.Buffer
	writer, err := age.Encrypt(&buffer, recipient)
	if err != nil {
		return nil, err
	}
	if _, err = writer.Write(plain); err != nil {
		return nil, err
	}
	if err = writer.Close(); err != nil {
		return nil, err
	}
	if buffer.Len() > limit {
		return nil, invalid
	}
	verified, err := decrypt(buffer.Bytes(), pass)
	defer clear(verified)
	if err != nil || !bytes.Equal(verified, plain) {
		return nil, invalid
	}
	return buffer.Bytes(), nil
}

// 文字列の葉だけを置換する。隣接する大きな数値や未知のフィールドは再解釈しない。
func replaceString(raw json.RawMessage, path []string, value string) (json.RawMessage, error) {
	if len(path) == 0 {
		if len(raw) == 0 || raw[0] != '"' {
			return nil, invalid
		}
		return json.Marshal(value)
	}
	if len(raw) == 0 {
		return nil, invalid
	}
	switch raw[0] {
	case '{':
		obj, err := object(raw)
		if err != nil {
			return nil, err
		}
		child, err := replaceString(obj[path[0]], path[1:], value)
		if err != nil {
			return nil, err
		}
		obj[path[0]] = child
		return json.Marshal(obj)
	case '[':
		var list []json.RawMessage
		i, err := strconv.Atoi(path[0])
		if err != nil || json.Unmarshal(raw, &list) != nil || i < 0 || i >= len(list) {
			return nil, invalid
		}
		child, err := replaceString(list[i], path[1:], value)
		if err != nil {
			return nil, err
		}
		list[i] = child
		return json.Marshal(list)
	}
	return nil, invalid
}

// 対象行だけを処理する。数値を含む未知の値は RawMessage のまま再出力する。
func item(data, request []byte) ([]byte, error) {
	row, err := object(data)
	if err != nil {
		return nil, err
	}
	var kind, status string
	if json.Unmarshal(row["kind"], &kind) != nil || json.Unmarshal(row["status"], &status) != nil || kind != "item" || status != "recovered" {
		return nil, invalid
	}
	if len(request) == 0 {
		var out bytes.Buffer
		if err := json.Indent(&out, row["details"], "", "  "); err != nil {
			return nil, invalid
		}
		return out.Bytes(), nil
	}
	var edit struct {
		Fields []struct {
			Path  []string
			Value string
		} `json:"fields"`
		Website *string `json:"website"`
		Title   *string `json:"title"`
		Details *string `json:"details"`
		Deleted *bool   `json:"deleted"`
	}
	if err := json.Unmarshal(request, &edit); err != nil {
		return nil, invalid
	}
	if edit.Title != nil {
		row["vault_title"], _ = json.Marshal(*edit.Title)
	}
	if edit.Website != nil {
		row["vault_url"], _ = json.Marshal(*edit.Website)
	}
	if edit.Deleted != nil {
		row["deleted"], _ = json.Marshal(*edit.Deleted)
	}
	if edit.Details != nil {
		raw := bytes.TrimSpace([]byte(*edit.Details))
		if len(raw) == 0 || raw[0] != '{' || !json.Valid(raw) {
			return nil, invalid
		}
		row["details"] = raw
	}
	for _, field := range edit.Fields {
		if len(field.Path) == 0 || len(field.Path) > 64 {
			return nil, invalid
		}
		updated, err := replaceString(row["details"], field.Path, field.Value)
		if err != nil {
			return nil, err
		}
		row["details"] = updated
	}
	return json.Marshal(row)
}

// JSON の元バイト列で先に上限を検査し、巨大な Base64 文字列を別途確保しない。
type candidateBytes []byte

func (p *candidateBytes) UnmarshalJSON(raw []byte) error {
	const maxBytes = 64 << 20
	if len(raw) < 2 || raw[0] != '"' || len(raw)-2 > base64.StdEncoding.EncodedLen(maxBytes) {
		return invalid
	}
	var decoded []byte
	if err := json.Unmarshal(raw, &decoded); err != nil || len(decoded) > maxBytes {
		return invalid
	}
	*p = decoded
	return nil
}

func preview(data []byte) ([]byte, error) {
	var record struct {
		Candidate candidateBytes `json:"candidate_base64"`
	}
	if err := json.Unmarshal(data, &record); err != nil || record.Candidate == nil {
		return nil, invalid
	}
	return record.Candidate, nil
}

//export KTTransform
func KTTransform(op C.int, input *C.uint8_t, n C.size_t, arg *C.uint8_t, m C.size_t, out **C.uint8_t, outLen *C.size_t) C.int {
	if n > limit || m > limit || (op <= 2 && (m == 0 || m > 65536)) {
		return 1
	}
	a := unsafe.Slice((*byte)(unsafe.Pointer(input)), int(n))
	b := unsafe.Slice((*byte)(unsafe.Pointer(arg)), int(m))
	var result []byte
	var err error
	switch op {
	case 1:
		result, err = decrypt(a, b)
	case 2:
		result, err = encrypt(a, b)
	case 3:
		result, err = item(a, b)
	case 4:
		result, err = preview(a)
	default:
		return 1
	}
	defer clear(result)
	if errors.Is(err, duplicate) {
		return 2
	}
	if err != nil || len(result) > limit {
		return 1
	}
	*out = (*C.uint8_t)(C.CBytes(result))
	*outLen = C.size_t(len(result))
	return 0
}
func main() {}
