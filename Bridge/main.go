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
	"fmt"
	"io"
	"maps"
	"sort"
	"strconv"
	"strings"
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
	return unseal(ciphertext, id)
}

// unseal は復号し、上限を超える中身を拒む。
func unseal(ciphertext []byte, id age.Identity) ([]byte, error) {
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

// seal は全員に宛てて暗号化し、上限を超える暗号文を拒む。
func seal(plain []byte, recipients ...age.Recipient) ([]byte, error) {
	var buffer bytes.Buffer
	writer, err := age.Encrypt(&buffer, recipients...)
	if err != nil {
		return nil, err
	}
	if _, err = writer.Write(plain); err != nil {
		return nil, err
	}
	if err = writer.Close(); err != nil || buffer.Len() > limit {
		return nil, invalid
	}
	return buffer.Bytes(), nil
}

func encrypt(plain, pass []byte) ([]byte, error) {
	recipient, err := age.NewScryptRecipient(string(pass))
	if err != nil {
		return nil, err
	}
	sealed, err := seal(plain, recipient)
	if err != nil {
		return nil, err
	}
	verified, err := decrypt(sealed, pass)
	defer clear(verified)
	if err != nil || !bytes.Equal(verified, plain) {
		return nil, invalid
	}
	return sealed, nil
}

// 共有用の保管庫の復号用の鍵（X25519 か、量子耐性の ML-KEM-768 + X25519）。docs/sharing.md の「Go と Swift の分担」の操作 6〜8。

// nativeIdentity は復号用の秘密鍵。stanza は、この鍵で開けるヘッダーの区間の種類。
type nativeIdentity struct {
	age.Identity
	stanza, secret, recipient string
}

func fromX25519(id *age.X25519Identity) nativeIdentity {
	return nativeIdentity{id, "X25519", id.String(), id.Recipient().String()}
}

func fromHybrid(id *age.HybridIdentity) nativeIdentity {
	return nativeIdentity{id, "mlkem768x25519", id.String(), id.Recipient().String()}
}

// parseIdentity は、age-keygen の出力の形（# の注釈の行を含む）から、秘密鍵をちょうど1つ読む。
func parseIdentity(text []byte) (nativeIdentity, error) {
	ids, err := age.ParseIdentities(bytes.NewReader(text))
	if err != nil || len(ids) != 1 {
		return nativeIdentity{}, invalid
	}
	switch id := ids[0].(type) {
	case *age.X25519Identity:
		return fromX25519(id), nil
	case *age.HybridIdentity:
		return fromHybrid(id), nil
	}
	return nativeIdentity{}, invalid
}

// keyPair は、text が空なら kind（"x25519" か "pq"）の鍵の組を作って「秘密鍵 LF 公開鍵」を返す。
// 空でなければ、その秘密鍵の公開鍵だけを返す。
func keyPair(text []byte, kind string) ([]byte, error) {
	if len(text) != 0 {
		id, err := parseIdentity(text)
		return []byte(id.recipient), err
	}
	var id nativeIdentity
	switch kind {
	case "x25519":
		key, err := age.GenerateX25519Identity()
		if err != nil {
			return nil, err
		}
		id = fromX25519(key)
	case "pq":
		key, err := age.GenerateHybridIdentity()
		if err != nil {
			return nil, err
		}
		id = fromHybrid(key)
	default:
		return nil, invalid
	}
	return []byte(id.secret + "\n" + id.recipient), nil
}

// parseRecipient は、公開鍵（age1… か age1pq1…）を1つ読む。
func parseRecipient(line string) (age.Recipient, error) {
	if strings.HasPrefix(line, "age1pq1") {
		return age.ParseHybridRecipient(line)
	}
	return age.ParseX25519Recipient(line)
}

// encryptTo は、LF で区切った公開鍵の全員に宛てて暗号化する。空の一覧、ほかの方式の公開鍵、重複を拒む。
// X25519 と量子耐性の公開鍵が混ざった一覧は、age が拒む。
func encryptTo(plain, list []byte) ([]byte, error) {
	var recipients []age.Recipient
	seen := map[string]bool{}
	for _, line := range strings.Split(string(list), "\n") {
		r, err := parseRecipient(line)
		// 大文字の表記でも重複を見つけられるよう、age が書き直した文字列と同じものだけを受け付ける。
		if err != nil || fmt.Sprint(r) != line || seen[line] {
			return nil, invalid
		}
		seen[line] = true
		recipients = append(recipients, r)
	}
	return seal(plain, recipients...)
}

// Unwrap は、ヘッダーの区間がすべて鍵と同じ種類のときだけ、鍵で開く。
// パスフレーズ方式やほかの方式の区間が混ざったファイルは、共有用の保管庫として受け付けない。
func (id nativeIdentity) Unwrap(stanzas []*age.Stanza) ([]byte, error) {
	for _, s := range stanzas {
		if s.Type != id.stanza {
			return nil, fmt.Errorf("unexpected stanza %q", s.Type)
		}
	}
	return id.Identity.Unwrap(stanzas)
}

func decryptWith(ciphertext, text []byte) ([]byte, error) {
	id, err := parseIdentity(text)
	if err != nil {
		return nil, err
	}
	return unseal(ciphertext, id)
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

// Kagitaba で追加した欄を入れる節の内部名と、追加した欄の内部名の接頭辞。
const customSection = "kagitaba_custom"
const customPrefix = "kagitaba_"

type fieldAdd struct {
	Key       string `json:"key"`
	Label     string `json:"label"`
	Concealed bool   `json:"concealed"`
	Multiline bool   `json:"multiline"`
	Value     string `json:"value"`
}

type fieldRename struct {
	Path  []string `json:"path"`
	Label string   `json:"label"`
}

// restructure は、Kagitaba で追加した欄の節だけを、改名、削除、追加の順に変える。
// 削除と改名のパスは ["sections", 節, "fields", 欄] で、編集を始めた時点の添字を指す。削除は添字の大きい順に行う。
// それ以外の節や欄、数値などの未知の値は RawMessage のまま保つ。不正な操作が1つでもあれば全体を失敗させる。
// 節と、追加した欄の節の欄は、すべて重複キーのないオブジェクトでなければならない（見分けられなければ操作しない）。
// expected が -2 でなければ、追加した欄の節がその位置（なければ -1）にあることを確かめる。戻り値の2つ目はその位置。
func restructure(raw json.RawMessage, renames []fieldRename, removes [][]string, adds []fieldAdd, expected int) (json.RawMessage, int, error) {
	details, err := object(raw)
	if err != nil {
		return nil, -1, err
	}
	sections, err := array(details, "sections")
	if err != nil {
		return nil, -1, err
	}
	custom := -1
	for i, section := range sections {
		obj, err := object(section)
		if err != nil {
			return nil, -1, err
		}
		if name, ok := stringOf(obj, "name"); ok && name == customSection {
			if custom >= 0 {
				return nil, -1, invalid
			}
			custom = i
		}
	}
	found := custom
	if expected != -2 && custom != expected {
		return nil, -1, invalid // 値の変更で追加先の節が変わった
	}
	var sectionObj map[string]json.RawMessage
	var fields []json.RawMessage
	names := map[string]bool{}
	if custom >= 0 {
		if sectionObj, err = object(sections[custom]); err != nil {
			return nil, -1, err
		}
		if fields, err = array(sectionObj, "fields"); err != nil {
			return nil, -1, err
		}
		for _, field := range fields {
			obj, err := object(field)
			if err != nil {
				return nil, -1, err
			}
			if name, ok := stringOf(obj, "n"); ok {
				names[name] = true
			}
		}
	}
	// 追加した欄だけを指すパスを、追加した欄の添字に直す。
	index := func(path []string) (int, error) {
		if custom < 0 || len(path) != 4 || path[0] != "sections" || path[1] != strconv.Itoa(custom) || path[2] != "fields" {
			return 0, invalid
		}
		j, err := strconv.Atoi(path[3])
		if err != nil || j < 0 || j >= len(fields) || strconv.Itoa(j) != path[3] {
			return 0, invalid
		}
		obj, err := object(fields[j])
		if err != nil {
			return 0, err
		}
		if name, ok := stringOf(obj, "n"); !ok || !strings.HasPrefix(name, customPrefix) {
			return 0, invalid
		}
		return j, nil
	}
	for _, rename := range renames {
		j, err := index(rename.Path)
		if err != nil || rename.Label == "" {
			return nil, -1, invalid
		}
		field, err := object(fields[j])
		if err != nil {
			return nil, -1, err
		}
		field["t"], _ = json.Marshal(rename.Label)
		if fields[j], err = json.Marshal(field); err != nil {
			return nil, -1, err
		}
	}
	targets := map[int]bool{}
	for _, path := range removes {
		j, err := index(path)
		if err != nil || targets[j] {
			return nil, -1, invalid
		}
		targets[j] = true
	}
	order := make([]int, 0, len(targets))
	for j := range targets {
		order = append(order, j)
	}
	sort.Sort(sort.Reverse(sort.IntSlice(order)))
	for _, j := range order {
		fields = append(fields[:j], fields[j+1:]...)
	}
	keys := map[string]bool{}
	for _, add := range adds {
		if add.Key == "" || add.Label == "" || keys[add.Key] || names[customPrefix+add.Key] {
			return nil, -1, invalid
		}
		keys[add.Key] = true
		kind := "string"
		if add.Concealed {
			kind = "concealed"
		}
		obj := map[string]any{"k": kind, "n": customPrefix + add.Key, "t": add.Label, "v": add.Value}
		if add.Multiline {
			// 1Password と同じ属性で、複数行の欄であることを残す。
			obj["a"] = map[string]string{"multiline": "yes"}
		}
		field, err := json.Marshal(obj)
		if err != nil {
			return nil, -1, err
		}
		fields = append(fields, field)
	}
	if custom < 0 {
		if len(adds) == 0 {
			return nil, -1, invalid
		}
		sectionObj = map[string]json.RawMessage{}
		sectionObj["name"], _ = json.Marshal(customSection)
		sectionObj["title"], _ = json.Marshal("追加した欄")
		sections = append(sections, nil)
		custom = len(sections) - 1
	}
	if sectionObj["fields"], err = json.Marshal(fields); err != nil {
		return nil, -1, err
	}
	if sections[custom], err = json.Marshal(sectionObj); err != nil {
		return nil, -1, err
	}
	if details["sections"], err = json.Marshal(sections); err != nil {
		return nil, -1, err
	}
	result, err := json.Marshal(details)
	return result, found, err
}

// array は obj[key] を配列として読む。キーがなければ空の配列、あって配列でなければ（null を含む）不正とする。
func array(obj map[string]json.RawMessage, key string) ([]json.RawMessage, error) {
	found, ok := obj[key]
	if !ok {
		return nil, nil
	}
	trimmed := bytes.TrimSpace(found)
	var list []json.RawMessage
	if len(trimmed) == 0 || trimmed[0] != '[' || json.Unmarshal(trimmed, &list) != nil {
		return nil, invalid
	}
	return list, nil
}

// stringOf は、オブジェクトの key（大文字・小文字を区別する）が文字列ならその値を返す。
func stringOf(obj map[string]json.RawMessage, key string) (string, bool) {
	var value string
	found, ok := obj[key]
	if !ok || len(bytes.TrimSpace(found)) == 0 || bytes.TrimSpace(found)[0] != '"' || json.Unmarshal(found, &value) != nil {
		return "", false
	}
	return value, true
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
		// Chrome 拡張機能で照合する、項目に加えたログイン先。正規の形かは Swift 側で確かめる。
		LoginOrigins *[]string     `json:"login_origins"`
		Details      *string       `json:"details"`
		Deleted      *bool         `json:"deleted"`
		Rename       []fieldRename `json:"rename"`
		Remove       [][]string    `json:"remove"`
		Add          []fieldAdd    `json:"add"`
		// 更新日時（Unix 秒）。中身を実際に変えたかは Swift 側で決め、変えたときだけ渡す。
		UpdatedAt *int64 `json:"updated_at"`
	}
	if err := json.Unmarshal(request, &edit); err != nil {
		return nil, invalid
	}
	if edit.Title != nil {
		row["vault_title"], _ = json.Marshal(*edit.Title)
	}
	if edit.Website != nil {
		row["vault_url"], _ = json.Marshal(*edit.Website)
		// 利用者がウェブサイトを書いた印。移行元の location と同じ値に戻した場合も、Chrome 拡張機能の照合に使う。
		row["vault_url_confirmed"] = json.RawMessage("true")
	}
	if edit.Deleted != nil {
		row["deleted"], _ = json.Marshal(*edit.Deleted)
	}
	if edit.LoginOrigins != nil {
		// 件数の上限は加える側（Swift）で守る。ここで拒むと、多すぎる一覧から減らす編集もできなくなる。
		for _, origin := range *edit.LoginOrigins {
			if origin == "" || len(origin) > 512 {
				return nil, invalid
			}
		}
		if len(*edit.LoginOrigins) == 0 {
			delete(row, "vault_login_origins")
		} else {
			row["vault_login_origins"], _ = json.Marshal(*edit.LoginOrigins)
		}
	}
	structural := len(edit.Rename)+len(edit.Remove)+len(edit.Add) > 0
	if edit.Details != nil && structural {
		return nil, invalid // 詳細 JSON の全体の置き換えと欄の追加・削除は同時に受け付けない
	}
	target := -2
	if structural {
		// 改名と削除の対象と追加先の節は、値を変える前の details で決める（値の変更で内部名を書き換えて対象を変えさせない）。
		var err error
		if _, target, err = restructure(row["details"], edit.Rename, edit.Remove, edit.Add, -2); err != nil {
			return nil, err
		}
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
	if structural {
		updated, _, err := restructure(row["details"], edit.Rename, edit.Remove, edit.Add, target)
		if err != nil {
			return nil, err
		}
		row["details"] = updated
	}
	if edit.UpdatedAt != nil {
		if *edit.UpdatedAt <= 0 || *edit.UpdatedAt > 253402300799 { // Swift が読める範囲（9999年末まで）
			return nil, invalid
		}
		row["vault_updated_at"], _ = json.Marshal(*edit.UpdatedAt)
	}
	return json.Marshal(row)
}

// 取り込み元の行と要求の直下に重複キーがないことを確かめる。
func importObjects(data, request []byte) (map[string]json.RawMessage, map[string]json.RawMessage, error) {
	// object は閉じ括弧までしか読まないので、後ろに別の値がないことも確かめる。
	if bytes.ContainsAny(data, "\r\n") || !json.Valid(data) || !json.Valid(request) {
		return nil, nil, invalid
	}
	row, err := object(data)
	if err != nil {
		return nil, nil, err
	}
	values, err := object(request)
	return row, values, err
}

// 取り込む行の直下だけを書き換え、指定のない値は RawMessage のまま残す。
func patchRow(data, patch []byte) ([]byte, error) {
	row, changes, err := importObjects(data, patch)
	if err != nil {
		return nil, err
	}
	if kind, _ := stringOf(row, "kind"); kind != "item" && kind != "attachment" {
		return nil, invalid
	}
	maps.Copy(row, changes)
	return json.Marshal(row)
}

// 個人用から写すのは details だけにする。来歴のキーが増えても共有されないよう、新しい行を組み立てる。
func personalItem(data, request []byte) ([]byte, error) {
	source, values, err := importObjects(data, request)
	if err != nil {
		return nil, err
	}
	kind, _ := stringOf(source, "kind")
	status, _ := stringOf(source, "status")
	details := source["details"]
	if kind != "item" || status != "recovered" || len(details) == 0 || details[0] != '{' {
		return nil, invalid
	}
	var at int64
	if json.Unmarshal(values["at"], &at) != nil || at <= 0 || at > 253402300799 {
		return nil, invalid
	}
	row := map[string]json.RawMessage{
		"kind": json.RawMessage(`"item"`), "status": json.RawMessage(`"recovered"`), "details": details,
		"vault_created_at": values["at"], "vault_updated_at": values["at"],
	}
	for _, key := range []string{"id", "vault_title", "vault_category"} {
		if s, ok := stringOf(values, key); !ok || (key == "id" && s == "") {
			return nil, invalid
		}
		row[key] = values[key]
	}
	// 移行元の location と照合した結果を Swift から受け取る。
	if _, present := values["vault_url"]; present {
		url, ok := stringOf(values, "vault_url")
		if !ok {
			return nil, invalid
		}
		if url != "" {
			if string(values["vault_url_confirmed"]) != "true" {
				return nil, invalid
			}
			row["vault_url"] = values["vault_url"]
			row["vault_url_confirmed"] = values["vault_url_confirmed"]
		}
	}
	if raw, present := values["vault_login_origins"]; present {
		var origins []json.RawMessage
		if json.Unmarshal(raw, &origins) != nil || origins == nil {
			return nil, invalid
		}
		for _, origin := range origins {
			if origin[0] != '"' {
				return nil, invalid
			}
		}
		if len(origins) != 0 {
			row["vault_login_origins"] = raw
		}
	}
	return json.Marshal(row)
}

// JSON の元バイト列で先に上限を検査し、巨大な Base64 文字列を別途確保しない。
type attachmentBytes struct {
	maxBytes int
	data     []byte
}

func (p *attachmentBytes) UnmarshalJSON(raw []byte) error {
	if p.data != nil || len(raw) < 2 || raw[0] != '"' || len(raw)-2 > base64.StdEncoding.EncodedLen(p.maxBytes) {
		return invalid
	}
	var decoded []byte
	if err := json.Unmarshal(raw, &decoded); err != nil || len(decoded) > p.maxBytes {
		return invalid
	}
	p.data = decoded
	return nil
}

func attachment(data []byte, maxBytes int) ([]byte, error) {
	var record struct {
		Candidate attachmentBytes `json:"candidate_base64"`
		Vault     attachmentBytes `json:"vault_data_base64"`
		Filename  json.RawMessage `json:"vault_filename"`
	}
	record.Candidate.maxBytes, record.Vault.maxBytes = maxBytes, maxBytes
	if err := json.Unmarshal(data, &record); err != nil {
		return nil, invalid
	}
	if record.Vault.data != nil || record.Filename != nil {
		var name string
		if record.Vault.data == nil || record.Candidate.data != nil || json.Unmarshal(record.Filename, &name) != nil || name == "" {
			return nil, invalid
		}
		return record.Vault.data, nil
	}
	if record.Candidate.data == nil {
		return nil, invalid
	}
	return record.Candidate.data, nil
}

//export KTTransform
func KTTransform(op C.int, input *C.uint8_t, n C.size_t, arg *C.uint8_t, m C.size_t, out **C.uint8_t, outLen *C.size_t) C.int {
	// パスフレーズ、公開鍵の一覧、秘密鍵を受け取る操作は、引数を必須にする。
	needsArg := op == 1 || op == 2 || op == 7 || op == 8
	if n > limit || m > limit || (needsArg && (m == 0 || m > 65536)) {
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
		result, err = attachment(a, 64<<20)
	case 5:
		result, err = attachment(a, limit)
	case 6:
		result, err = keyPair(a, string(b))
	case 7:
		result, err = encryptTo(a, b)
	case 8:
		result, err = decryptWith(a, b)
	case 9:
		result, err = patchRow(a, b)
	case 10:
		result, err = personalItem(a, b)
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
