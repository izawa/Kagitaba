// fixture は、Kagitaba の画面を手作業で確かめるための架空の保管庫を作る。
// 値はすべて架空で、docs/manual-test.md の手順と対応している。
//
//	go run ./tools/fixture <出力ディレクトリ>
package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"strings"

	"filippo.io/age"
)

// Passphrase は手作業確認用の保管庫のパスフレーズ。docs/manual-test.md に記す。
const Passphrase = "手作業確認用の架空の合言葉"

type row map[string]any

func source(typeName, title, location string) string {
	raw, _ := json.Marshal(map[string]string{"typeName": typeName, "title": title, "location": location})
	return base64.StdEncoding.EncodeToString(raw)
}

func id(n int) string { return fmt.Sprintf("%032X", n) }

func item(n int, typeName, title, location string, details map[string]any, extra row) row {
	r := row{"kind": "item", "id": id(n), "status": "recovered", "path": "data/default/" + id(n) + ".1password",
		"source_base64": source(typeName, title, location), "details": details, "deleted": false}
	for k, v := range extra {
		if v == nil {
			delete(r, k)
		} else {
			r[k] = v
		}
	}
	return r
}

func login(user, pass, notes string) map[string]any {
	return map[string]any{"fields": []any{
		map[string]any{"name": "username", "designation": "username", "value": user},
		map[string]any{"name": "password", "designation": "password", "type": "P", "value": pass},
	}, "notesPlain": notes}
}

func attachment(parent, child int, candidate []byte, extra row) []row {
	dir := "a/default/files/" + id(parent)
	r := row{"kind": "attachment", "id": id(child), "parent_candidate": id(parent), "path": dir + "/" + id(child),
		"status": "candidate", "source_base64": base64.StdEncoding.EncodeToString([]byte("Salted__架空の暗号文")),
		"candidate_base64": base64.StdEncoding.EncodeToString(candidate), "issues": []string{"attachment_needs_verification"}}
	for k, v := range extra {
		r[k] = v
	}
	return []row{r}
}

func definition(parent, child int, name string) row {
	raw, _ := json.Marshal(map[string]string{"filename": name})
	return row{"kind": "definition", "id": id(child), "parent_candidate": id(parent), "status": "preserved",
		"path": "a/default/files/" + id(parent) + "/" + id(child) + ".def", "source_base64": base64.StdEncoding.EncodeToString(raw)}
}

func picture() []byte {
	img := image.NewRGBA(image.Rect(0, 0, 240, 160))
	for y := 0; y < 160; y++ {
		for x := 0; x < 240; x++ {
			img.Set(x, y, color.RGBA{uint8(x), uint8(y + 60), 160, 255})
		}
	}
	var out bytes.Buffer
	png.Encode(&out, img)
	return out.Bytes()
}

// document は2ページの最小の PDF を作る。ページごとに塗りの濃さを変える。
func document() []byte {
	objects := []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 /Resources << >> >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 260] /Contents 4 0 R >>",
		"",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 260] /Contents 6 0 R >>",
		"",
	}
	for i, shade := range []string{"0.25", "0.75"} {
		body := shade + " g 20 20 160 220 re f"
		objects[3+i*2] = fmt.Sprintf("<< /Length %d >>\nstream\n%s\nendstream", len(body), body)
	}
	var out bytes.Buffer
	out.WriteString("%PDF-1.4\n")
	offsets := make([]int, len(objects))
	for i, object := range objects {
		offsets[i] = out.Len()
		fmt.Fprintf(&out, "%d 0 obj\n%s\nendobj\n", i+1, object)
	}
	start := out.Len()
	fmt.Fprintf(&out, "xref\n0 %d\n0000000000 65535 f \n", len(objects)+1)
	for _, offset := range offsets {
		fmt.Fprintf(&out, "%010d 00000 n \n", offset)
	}
	fmt.Fprintf(&out, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objects)+1, start)
	return out.Bytes()
}

func rows() []row {
	var r []row
	r = append(r, row{"kind": "header", "schema": 2, "source_format": "agilekeychain", "source_path": "/架空/Personal.agilekeychain",
		"profile": "default", "exported_at": "2026-11-29T00:00:00Z", "backup_at": nil})
	// 通常のログイン項目。コピー、検索、編集を確かめる。
	r = append(r, item(1, "webforms.WebForm", "架空のメール", "https://mail.example.invalid",
		login("alice@example.invalid", "架空のパスワード-1", "架空のノート\n二行目"), nil))
	// ユーザー名の欄が2つある項目。2つ目のユーザー名でも検索できることを確かめる。
	r = append(r, item(2, "webforms.WebForm", "架空のショップ", "https://shop.example.invalid", map[string]any{"fields": []any{
		map[string]any{"designation": "username", "value": ""},
		map[string]any{"designation": "username", "value": "bob-shopper"},
		map[string]any{"designation": "password", "value": "架空のパスワード-2"},
	}}, nil))
	// 独自フィールドを持つセキュアノート。
	r = append(r, item(3, "securenotes.SecureNote", "架空の金庫メモ", "", map[string]any{"notesPlain": "架空の暗証の控え",
		"sections": []any{map[string]any{"fields": []any{map[string]any{"t": "架空の番号", "v": "0000-1111"}}}}}, nil))
	// 添付が3つある項目（テキスト、画像、PDF）と、16進表示になる添付。
	r = append(r, item(4, "webforms.WebForm", "架空の添付つき項目", "https://files.example.invalid", login("carol", "架空のパスワード-4", ""), nil))
	r = append(r, attachment(4, 41, []byte("架空の添付ファイルの本文です。\n二行目です。\n"), nil)...)
	r = append(r, definition(4, 41, "架空の資料.txt"))
	r = append(r, attachment(4, 42, picture(), nil)...)
	r = append(r, definition(4, 42, "架空の画像.png"))
	r = append(r, attachment(4, 43, document(), nil)...)
	r = append(r, definition(4, 43, "架空の書類.pdf"))
	r = append(r, attachment(4, 44, []byte{0, 1, 2, 3, 255, 254, 253}, nil)...)
	// ゴミ箱の項目。添付ごとの完全削除を確かめる。
	r = append(r, item(5, "webforms.WebForm", "架空のゴミ箱の項目", "https://old.example.invalid", login("dave", "架空のパスワード-5", ""), row{"deleted": true}))
	r = append(r, attachment(5, 51, []byte("完全削除で消える架空の添付です。"), nil)...)
	r = append(r, definition(5, 51, "消える資料.txt"))
	// 削除状態が未確定の項目（索引と項目で食い違う、項目の削除フラグを解釈できない）。
	r = append(r, item(6, "webforms.WebForm", "架空の未確定の項目（食い違い）", "https://conflict.example.invalid", login("erin", "架空のパスワード-6", ""),
		row{"deleted": nil, "index_deleted": false, "item_deleted": true, "issues": []string{"deletion_conflict"}}))
	r = append(r, item(7, "securenotes.SecureNote", "架空の未確定の項目（解釈不能）", "", map[string]any{"notesPlain": "架空の未確定のノート"},
		row{"deleted": nil, "index_deleted": true, "issues": []string{"item_deletion_unknown"}}))
	// 読み取り専用で未確定のまま残る墓標。
	r = append(r, item(8, "system.Tombstone", "架空の削除記録", "", nil,
		row{"details": nil, "deleted": nil, "index_deleted": false, "item_deleted": true, "issues": []string{"deletion_conflict"}}))
	// UUID が重複する2件と、親を決められなかった添付。
	r = append(r, item(9, "webforms.WebForm", "架空の重複した項目（一つ目）", "", login("frank", "架空のパスワード-9a", ""), row{"issues": []string{"item_duplicate"}}))
	r = append(r, item(9, "webforms.WebForm", "架空の重複した項目（二つ目）", "", login("frank", "架空のパスワード-9b", ""),
		row{"issues": []string{"item_duplicate", "filename_mismatch"}, "path": "data/default/別名.1password"}))
	r = append(r, attachment(9, 91, []byte("親を決められなかった架空の添付"), row{"issues": []string{"attachment_parent_unresolved", "attachment_needs_verification"}})...)
	// 救出に失敗した項目。
	r = append(r, row{"kind": "item", "id": id(10), "status": "failed", "path": "data/default/" + id(10) + ".1password",
		"source_base64": source("webforms.WebForm", "架空の読めなかった項目", ""), "deleted": false, "issues": []string{"item_decryption_failed"}})
	// 未知の行。保存しても変わらないことを確かめる。
	r = append(r, row{"kind": "issue", "path": "data/default/broken.1password", "status": "failed", "issues": []string{"item_invalid_or_unreadable"}})
	r = append(r, row{"kind": "summary", "summary": map[string]any{"items": 11, "items_recovered": 10, "items_failed": 1}})
	return r
}

func run(dir string) error {
	var plain bytes.Buffer
	for _, r := range rows() {
		line, err := json.Marshal(r)
		if err != nil {
			return err
		}
		plain.Write(line)
		plain.WriteByte('\n')
	}
	recipient, err := age.NewScryptRecipient(Passphrase)
	if err != nil {
		return err
	}
	var cipher bytes.Buffer
	writer, err := age.Encrypt(&cipher, recipient)
	if err != nil {
		return err
	}
	if _, err = writer.Write(plain.Bytes()); err != nil {
		return err
	}
	if err = writer.Close(); err != nil {
		return err
	}
	// 新しく作るディレクトリだけを 0700 にする。既存のディレクトリの権限は変えない。
	if err = os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	name := filepath.Join(dir, "手作業確認用.age")
	if _, err = os.Lstat(name); err == nil {
		return fmt.Errorf("%s はすでにあります。作り直す場合は削除してから実行してください", name)
	}
	// 書き終えた一時ファイルを最終名にリンクする。途中で失敗しても不完全な保管庫を残さない。
	tmp, err := os.CreateTemp(dir, ".fixture-*.partial")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if err = tmp.Chmod(0o600); err == nil {
		_, err = tmp.Write(cipher.Bytes())
	}
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err = os.Link(tmp.Name(), name); errors.Is(err, os.ErrExist) {
		return fmt.Errorf("%s はすでにあります。作り直す場合は削除してから実行してください", name)
	} else if err != nil {
		return err
	}
	fmt.Println(name)
	return nil
}

func main() {
	if len(os.Args) != 2 || strings.TrimSpace(os.Args[1]) == "" {
		fmt.Fprintln(os.Stderr, "使い方: go run ./tools/fixture <出力ディレクトリ>")
		os.Exit(2)
	}
	if err := run(os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
