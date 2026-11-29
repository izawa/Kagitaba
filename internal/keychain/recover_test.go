package keychain

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const synth = "../../testdata/synthetic/input"

func TestMasterKeyValidation(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join(synth, keysName))
	if err != nil {
		t.Fatal(err)
	}
	var keys struct {
		SL5, SL3 string
		List     []keyEntry `json:"list"`
	}
	if err = json.Unmarshal(raw, &keys); err != nil {
		t.Fatal(err)
	}
	original := keys.List[0]
	subkey := original
	subkey.Identifier = "secondary"
	pass := []byte("架空の合言葉")
	keys.SL3 = subkey.Identifier
	keys.List = append(keys.List, subkey, original)
	b, _ := json.Marshal(keys)
	r, err := loadKeys(b, pass)
	if err != nil || len(r.keys) != 2 || r.issues != 1 {
		t.Fatal("同一鍵の重複")
	}
	r.clear()
	keys.List[2].Iterations = json.RawMessage("2000")
	b, _ = json.Marshal(keys)
	for _, p := range [][]byte{nil, pass} {
		if _, err := loadKeys(b, p); err == nil {
			t.Fatal("主鍵の競合を検出できません")
		}
	}
	keys.List = []keyEntry{subkey}
	b, _ = json.Marshal(keys)
	if _, err := loadKeys(b, pass); err == nil {
		t.Fatal("主鍵の欠落を検出できません")
	}
	for _, invalid := range []string{`{"list":[null]}`, `{"SL5":"a","list":[{"identifier":"a"}]}`} {
		if _, err := loadKeys([]byte(invalid), nil); err == nil {
			t.Fatal("鍵一覧の構造")
		}
	}
}

func TestDeletionConflictAndEmptyPayload(t *testing.T) {
	r := Record{Raw: []byte{}, Candidate: []byte{}}
	r.deletion(envelope{Trashed: json.RawMessage("false")}, new(true))
	b, err := json.Marshal(r)
	if err != nil || r.Deleted != nil || len(r.Notes) != 1 || r.Notes[0] != "deletion_conflict" {
		t.Fatal("削除状態の競合")
	}
	for _, part := range []string{`"source_base64":""`, `"candidate_base64":""`, `"index_deleted":true`, `"item_deleted":false`} {
		if !bytes.Contains(b, []byte(part)) {
			t.Fatal(part)
		}
	}
}

func TestInspectInvalidStructure(t *testing.T) {
	temp := t.TempDir()
	vault := filepath.Join(temp, "v.agilekeychain")
	if err := os.CopyFS(vault, os.DirFS(synth)); err != nil {
		t.Fatal(err)
	}
	large := filepath.Join(vault, "data/default/sample.def")
	if err := os.Truncate(large, maxItem+1); err != nil {
		t.Fatal(err)
	}
	attach := filepath.Join(vault, "a/default/files")
	if err := os.Rename(attach, filepath.Join(temp, "saved")); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(attach, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(vault, keysName), []byte(`{"list":[null]}`), 0600); err != nil {
		t.Fatal(err)
	}
	v, err := Open(vault)
	if err != nil {
		t.Fatal(err)
	}
	defer v.Close()
	s, err := v.Run(nil, nil)
	if err != nil || s.Issues["definition_unreadable"] != 1 || s.Issues["attachment_directory_invalid"] != 1 || s.Issues["keys_invalid_or_missing"] != 1 {
		t.Fatal(s, err)
	}
}

func TestInputPathWithLinkAndParent(t *testing.T) {
	temp := t.TempDir()
	real := filepath.Join(temp, "outer", "child")
	if err := os.MkdirAll(real, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(real, filepath.Join(temp, "alias")); err != nil {
		t.Fatal(err)
	}
	vault := filepath.Join(temp, "outer", "v.agilekeychain")
	if err := os.CopyFS(vault, os.DirFS(synth)); err != nil {
		t.Fatal(err)
	}
	v, err := Open(temp + "/alias/../v.agilekeychain")
	if err != nil {
		t.Fatal(err)
	}
	defer v.Close()
	for _, p := range []string{vault, filepath.Join(vault, "data", "default")} {
		info, err := os.Stat(p)
		if err != nil || !v.ContainsDir(info) {
			t.Fatal("保管庫内のディレクトリを識別できません")
		}
	}
}

func TestPartialRecovery(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "sample.agilekeychain")
	if err := os.CopyFS(dir, os.DirFS(synth)); err != nil {
		t.Fatal(err)
	}
	itemPath := filepath.Join(dir, dataDir, "00000000000000000000000000000001.1password")
	raw, err := os.ReadFile(itemPath)
	if err != nil {
		t.Fatal(err)
	}
	var item map[string]json.RawMessage
	if err = json.Unmarshal(raw, &item); err != nil {
		t.Fatal(err)
	}
	item["encrypted"] = json.RawMessage(`"broken"`)
	data, err := json.Marshal(item)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(itemPath, data, 0600); err != nil {
		t.Fatal(err)
	}
	indexPath := filepath.Join(dir, indexName)
	raw, err = os.ReadFile(indexPath)
	if err != nil {
		t.Fatal(err)
	}
	var rows []json.RawMessage
	if err = json.Unmarshal(raw, &rows); err != nil {
		t.Fatal(err)
	}
	rows[5] = rows[0]
	data, err = json.Marshal(rows)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(indexPath, data, 0600); err != nil {
		t.Fatal(err)
	}
	v, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer v.Close()
	var failed, attached bool
	s, err := v.Run([]byte("架空の合言葉"), func(r Record) error {
		switch r.Kind {
		case "item":
			if r.Status == "failed" {
				failed = bytes.Contains(r.Raw, []byte("broken"))
			}
		case "attachment":
			attached = r.Status == "preserved" && len(r.Raw) > 0 && r.Candidate == nil
		}
		return nil
	})
	if err != nil || !failed || !attached || s.Recovered != 5 || s.Failed != 1 || s.Issues["item_unindexed"] != 1 || s.Issues["index_duplicate"] != 1 {
		t.Fatal(s, err)
	}
}

func TestInspectLegacyKeyText(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join(synth, keysName))
	if err != nil {
		t.Fatal(err)
	}
	var keys struct {
		SL5  string
		List []keyEntry `json:"list"`
	}
	if err = json.Unmarshal(raw, &keys); err != nil {
		t.Fatal(err)
	}
	entry := keys.List[0]
	entry.Data += "\x00\n"
	entry.Validation += "\r\n\x00"
	entry.Iterations = json.RawMessage("null")
	keys.List = []keyEntry{entry}
	data, err := json.Marshal(keys)
	if err != nil {
		t.Fatal(err)
	}
	data = append([]byte{0xef, 0xbb, 0xbf}, data...)
	for _, pass := range [][]byte{nil, []byte("架空の合言葉")} {
		r, err := loadKeys(data, pass)
		if err != nil || r.issues != 0 {
			t.Fatal(err)
		}
		r.clear()
	}
	if _, err := loadKeys(data, []byte("誤り")); err != errKey {
		t.Fatal("主鍵の検証")
	}
	entry.Data = "invalid!"
	keys.List = []keyEntry{entry}
	data, err = json.Marshal(keys)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := loadKeys(data, nil); err != keyProblem("key_base64_invalid") {
		t.Fatal(err)
	}
}

func TestAttachmentSidecarAccounting(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "v.agilekeychain")
	if err := os.CopyFS(dir, os.DirFS(synth)); err != nil {
		t.Fatal(err)
	}
	const id = "000000000000000000000000000000AB"
	base := filepath.Join(dir, "a/default/files/00000000000000000000000000000001", id)
	if err := os.Rename(filepath.Join(filepath.Dir(base), "00000000000000000000000000000007"), base); err != nil {
		t.Fatal(err)
	}
	for _, suffix := range []string{".def", ".icn", ".unknown"} {
		if err := os.WriteFile(filepath.Join(filepath.Dir(base), strings.ToLower(id))+suffix, []byte(suffix), 0600); err != nil {
			t.Fatal(err)
		}
	}
	v, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer v.Close()
	for _, pass := range [][]byte{nil, []byte("架空の合言葉")} {
		saved := 0
		s, err := v.Run(pass, func(r Record) error {
			if r.ID == id && (r.Kind == "icon" || r.Kind == "definition") && pass != nil {
				if !bytes.Equal(r.Raw, []byte(filepath.Ext(r.Path))) || r.Parent == "" {
					t.Fatal("付随ファイルが欠落")
				}
				saved++
			}
			return nil
		})
		if err != nil || s.Attachments != 2 || s.AttachmentSidecars["icon"] != 1 || s.AttachmentSidecars["definition"] != 1 || s.Issues["attachment_path_unknown"] != 1 || pass != nil && saved != 2 {
			t.Fatal(s, err)
		}
	}
}
