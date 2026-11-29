package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"filippo.io/age"
	"izawa.org/kagitaba/internal/keychain"
)

const master = "架空の合言葉"
const archivePass = "架空の出力専用パスフレーズ"

func fixture(t *testing.T) string {
	t.Helper()
	dest := filepath.Join(t.TempDir(), "sample.agilekeychain")
	if err := os.CopyFS(dest, os.DirFS("../../testdata/synthetic/input")); err != nil {
		t.Fatal(err)
	}
	return dest
}

func snapshot(t *testing.T, dir string) map[string][32]byte {
	t.Helper()
	result := map[string][32]byte{}
	err := fs.WalkDir(os.DirFS(dir), ".", func(p string, e fs.DirEntry, err error) error {
		if err != nil || e.IsDir() {
			return err
		}
		data, err := os.ReadFile(filepath.Join(dir, p))
		result[p] = sha256.Sum256(data)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return result
}

func invoke(t *testing.T, want int, args []string, passwords ...string) keychain.Summary {
	t.Helper()
	var stdout bytes.Buffer
	code, err := run(args, &stdout, func(string) ([]byte, error) {
		if len(passwords) == 0 {
			return nil, errors.New("予期しない入力要求")
		}
		p := passwords[0]
		passwords = passwords[1:]
		return []byte(p), nil
	})
	if code != want {
		t.Fatalf("code=%d err=%v", code, err)
	}
	for _, secret := range []string{master, archivePass, "架空の標題", "架空の値", "一行目", args[1]} {
		if strings.Contains(stdout.String(), secret) || err != nil && strings.Contains(err.Error(), secret) {
			t.Fatal("機密値を表示しました")
		}
	}
	var s keychain.Summary
	if want < 2 && json.Unmarshal(stdout.Bytes(), &s) != nil {
		t.Fatal("集計がありません")
	}
	return s
}

func TestRoundTrip(t *testing.T) {
	dir := fixture(t)
	before := snapshot(t, dir)
	dest := filepath.Join(t.TempDir(), "export.age")
	// build.sh test は、この出力を Kagitaba の試験（Tests/RoundTrip.swift）で開く。
	if out := os.Getenv("KAGITABA_INTEROP_ARCHIVE"); out != "" {
		dest = out
	}
	s := invoke(t, 0, []string{"inspect", dir})
	if s.Items != 6 || s.Attachments != 1 || s.Deleted != 1 || s.Recovered != 0 {
		t.Fatal(s)
	}
	s = invoke(t, 1, []string{"verify", dir}, master)
	if s.Recovered != 6 || s.Preserved != 1 || s.Candidates != 1 || len(s.Issues) != 1 {
		t.Fatal(s)
	}
	s = invoke(t, 1, []string{"dump", dir, dest}, master, archivePass, archivePass)
	stat, err := os.Stat(dest)
	if err != nil || stat.Mode().Perm() != 0600 {
		t.Fatal("出力権限")
	}
	data, err := os.ReadFile(dest)
	if err != nil || bytes.Contains(data, []byte("架空")) || !bytes.HasPrefix(data, []byte("age-encryption.org/v1")) {
		t.Fatal("暗号化出力")
	}
	id, err := age.NewScryptIdentity(archivePass)
	if err != nil {
		t.Fatal(err)
	}
	stream, err := age.Decrypt(bytes.NewReader(data), id)
	if err != nil {
		t.Fatal(err)
	}
	decoder := json.NewDecoder(stream)
	count := map[string]int{}
	for {
		var raw json.RawMessage
		err := decoder.Decode(&raw)
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		var r keychain.Record
		if json.Unmarshal(raw, &r) != nil {
			t.Fatal("レコード形式")
		}
		count[r.Kind]++
		switch r.Kind {
		case "header":
			var h header
			if err := json.Unmarshal(raw, &h); err != nil || h.Schema != 2 {
				t.Fatal("スキーマ番号")
			}
		case "item":
			if !bytes.Contains(r.Raw, []byte("futureOuter")) || !bytes.Contains(r.Details, []byte("9007199254740993")) || !bytes.Contains(r.Details, []byte("一行目")) {
				t.Fatal("項目欠損")
			}
		case "attachment":
			if !bytes.Equal(r.Candidate, []byte("synthetic attachment\x00\xff")) || len(r.Raw) == 0 || r.Parent == "" {
				t.Fatal("添付欠損")
			}
		case "summary":
			var end struct{ Summary keychain.Summary }
			if json.Unmarshal(raw, &end) != nil || end.Summary.Recovered != s.Recovered {
				t.Fatal("末尾の集計")
			}
		}
	}
	if count["header"] != 1 || count["keyset"] != 1 || count["index"] != 1 || count["item"] != 6 || count["attachment"] != 1 || count["definition"] != 1 || count["summary"] != 1 {
		t.Fatal(count)
	}
	after := snapshot(t, dir)
	if len(before) != len(after) {
		t.Fatal("入力ファイル数が変化")
	}
	for p, hash := range before {
		if after[p] != hash {
			t.Fatal("入力が変化")
		}
	}
}

func TestOutputFailures(t *testing.T) {
	dir := fixture(t)
	parent := t.TempDir()
	dest := filepath.Join(parent, "archive.age")
	invoke(t, 2, []string{"dump", dir, dest}, "誤り", archivePass, archivePass)
	invoke(t, 2, []string{"dump", dir, dest}, master, archivePass, "不一致")
	if files, err := os.ReadDir(parent); err != nil || len(files) != 0 {
		t.Fatal("失敗後に出力が残った")
	}
	if err := os.WriteFile(dest, []byte("existing"), 0600); err != nil {
		t.Fatal(err)
	}
	invoke(t, 2, []string{"dump", dir, dest}, master, archivePass, archivePass)
	b, _ := os.ReadFile(dest)
	if string(b) != "existing" {
		t.Fatal("上書き")
	}
	alias := filepath.Join(parent, "alias")
	if err := os.Symlink(dir, alias); err != nil {
		t.Fatal(err)
	}
	for _, d := range []string{dir, alias} {
		invoke(t, 2, []string{"dump", dir, filepath.Join(d, "inside.age")}, master, archivePass, archivePass)
	}
	if _, err := os.Stat(filepath.Join(dir, "inside.age")); !errors.Is(err, fs.ErrNotExist) {
		t.Fatal("入力に書き込み")
	}
}

func TestDamagedRecords(t *testing.T) {
	dir := fixture(t)
	d := filepath.Join(dir, "data", "default")
	path1 := filepath.Join(d, "00000000000000000000000000000001.1password")
	raw, err := os.ReadFile(path1)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(d, "conflict.1password"), raw, 0600); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(d, "00000000000000000000000000000002.1password"), []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	if err = os.Symlink("/dev/zero", filepath.Join(d, "link.1password")); err != nil {
		t.Fatal(err)
	}
	s := invoke(t, 1, []string{"verify", dir}, master)
	if s.Failed != 2 || s.Items != 8 || s.Recovered != 6 || s.Issues["item_duplicate"] != 1 || s.Issues["indexed_item_missing"] != 1 || s.Issues["attachment_parent_unresolved"] != 1 {
		t.Fatal(s)
	}
	if err = os.WriteFile(filepath.Join(d, "contents.js"), []byte("alert(1)"), 0600); err != nil {
		t.Fatal(err)
	}
	s = invoke(t, 1, []string{"inspect", dir})
	if s.Issues["index_invalid_or_missing"] != 1 {
		t.Fatal(s)
	}
	if err = os.Remove(filepath.Join(d, "encryptionKeys.js")); err != nil {
		t.Fatal(err)
	}
	invoke(t, 2, []string{"verify", dir}, master)
}
