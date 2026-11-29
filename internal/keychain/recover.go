package keychain

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"path"
	"sort"
	"strings"
	"unicode/utf8"
)

// Record は暗号化アーカイブの中だけに書く。Path は入力ルートからの相対名。
type Record struct {
	Kind         string          `json:"kind"`
	Path         string          `json:"path,omitempty"`
	ID           string          `json:"id,omitempty"`
	Parent       string          `json:"parent_candidate,omitempty"`
	Status       string          `json:"status"`
	Notes        []string        `json:"issues,omitempty"`
	IndexDeleted *bool           `json:"index_deleted,omitempty"`
	ItemDeleted  *bool           `json:"item_deleted,omitempty"`
	Deleted      *bool           `json:"deleted,omitempty"`
	Raw          []byte          `json:"source_base64,omitzero"`
	Details      json.RawMessage `json:"details,omitempty"`
	Candidate    []byte          `json:"candidate_base64,omitzero"`
}

type Summary struct {
	Files              int            `json:"files"`
	Bytes              int64          `json:"bytes"`
	Items              int            `json:"items"`
	Recovered          int            `json:"items_recovered"`
	Failed             int            `json:"items_failed"`
	Deleted            int            `json:"items_deleted"`
	Attachments        int            `json:"attachments"`
	AttachmentSidecars map[string]int `json:"attachment_sidecars,omitempty"`
	KeyDiagnostic      string         `json:"key_diagnostic,omitempty"`
	Preserved          int            `json:"attachments_preserved"`
	Candidates         int            `json:"attachments_with_candidate"`
	Skipped            map[string]int `json:"excluded"`
	Issues             map[string]int `json:"issues"`
}

func issue(p, reason string) Record {
	return Record{Kind: "issue", Path: p, Status: "failed", Notes: []string{reason}}
}

type Sink func(Record) error

type scan struct {
	v          *Vault
	ring       *keyring
	sink       Sink
	summary    Summary
	indexKnown bool
	index      map[string]*bool // 削除フラグ
	seen       map[string]int
	parentKey  map[string][]byte
}

func (s *scan) emit(r Record) error {
	for _, note := range r.Notes {
		s.summary.Issues[note]++
	}
	if s.sink != nil {
		return s.sink(r)
	}
	return nil
}

func idValid(id string) bool {
	if len(id) != 32 {
		return false
	}
	_, err := hex.DecodeString(id)
	return err == nil
}

func (s *scan) readIndex() error {
	raw, err := s.v.read(indexName, maxItem)
	rec := Record{Kind: "index", Path: indexName, Status: "checked", Raw: raw}
	var rows []json.RawMessage
	if err != nil || !utf8.Valid(raw) || json.Unmarshal(raw, &rows) != nil || rows == nil || len(rows) > maxEntries {
		rec.Status = "failed"
		rec.Notes = []string{"index_invalid_or_missing"}
		return s.emit(rec)
	}
	s.indexKnown = true
	for _, row := range rows {
		var fields []json.RawMessage
		var id string
		var flag *bool
		if json.Unmarshal(row, &fields) != nil || len(fields) == 0 || json.Unmarshal(fields[0], &id) != nil || !idValid(id) {
			s.summary.Issues["index_row_invalid"]++
			continue
		}
		if len(fields) > 7 {
			flag = deletionFlag(fields[7])
			if flag == nil {
				s.summary.Issues["index_deletion_unknown"]++
			}
		}
		id = strings.ToUpper(id)
		if _, ok := s.index[id]; ok {
			s.summary.Issues["index_duplicate"]++
			flag = nil
		}
		s.index[id] = flag
	}
	return s.emit(rec)
}

type envelope struct {
	UUID, KeyID, SecurityLevel, Encrypted, TypeName string
	OpenContents                                    struct{ SecurityLevel string }
	Trashed                                         json.RawMessage
}

func deletionFlag(raw json.RawMessage) *bool {
	switch string(raw) {
	case "true", `"Y"`, "1":
		return new(true)
	case "false", `"N"`, "0":
		return new(false)
	default:
		return nil
	}
}

func (r *Record) deletion(item envelope, indexFlag *bool) {
	r.ItemDeleted = deletionFlag(item.Trashed)
	if item.TypeName == "system.Tombstone" {
		r.ItemDeleted = new(true)
	}
	r.IndexDeleted = indexFlag
	switch {
	case len(item.Trashed) > 0 && r.ItemDeleted == nil:
		r.Notes = append(r.Notes, "item_deletion_unknown")
	case r.ItemDeleted != nil && indexFlag != nil && *r.ItemDeleted != *indexFlag:
		r.Notes = append(r.Notes, "deletion_conflict")
	case r.ItemDeleted != nil:
		r.Deleted = r.ItemDeleted
	default:
		r.Deleted = indexFlag
	}
}

func (s *scan) item(f entry) error {
	s.summary.Items++
	r := Record{Kind: "item", Path: f.name, Status: "failed"}
	raw, err := s.v.read(f.name, maxItem)
	var item envelope
	r.Raw = raw
	if err != nil || !utf8.Valid(raw) || json.Unmarshal(raw, &item) != nil || !idValid(item.UUID) {
		r.Notes = []string{"item_invalid_or_unreadable"}
	} else {
		r.ID = item.UUID
		id := strings.ToUpper(item.UUID)
		s.seen[id]++
		if s.seen[id] > 1 {
			r.Notes = append(r.Notes, "item_duplicate")
			delete(s.parentKey, id)
		}
		if !strings.EqualFold(path.Base(f.name), id+".1password") {
			r.Notes = append(r.Notes, "filename_mismatch")
		}
		trashed, ok := s.index[id]
		if s.indexKnown && !ok {
			r.Notes = append(r.Notes, "item_unindexed")
		}
		r.deletion(item, trashed)
		if r.Deleted != nil && *r.Deleted {
			s.summary.Deleted++
		}
		if s.ring == nil {
			r.Status = "inspected"
		} else if item.TypeName == "system.Tombstone" && item.Encrypted == "" {
			r.Status = "recovered"
		} else {
			keyID := item.KeyID
			if keyID == "" {
				level := item.SecurityLevel
				if level == "" {
					level = item.OpenContents.SecurityLevel
				}
				if level == "" {
					level = "SL5"
				}
				keyID = s.ring.levels[level]
			}
			key := s.ring.keys[keyID]
			body, e := decodeCiphertext(item.Encrypted)
			if e == nil && key != nil {
				plain, e := decryptBody(body, key)
				defer clear(plain)
				trimmed := bytes.TrimSpace(plain)
				if e == nil && json.Valid(trimmed) && utf8.Valid(trimmed) && trimmed[0] == '{' {
					r.Details = trimmed
					r.Status = "recovered"
					if s.seen[id] == 1 {
						s.parentKey[id] = key
					}
				}
			}
			if r.Status == "failed" {
				r.Notes = append(r.Notes, "item_decryption_failed")
			}
		}
	}
	switch r.Status {
	case "recovered":
		s.summary.Recovered++
	case "failed":
		s.summary.Failed++
	}
	return s.emit(r)
}

// 本体と同じディレクトリ・識別子を持つ既知の付随ファイルだけを分類する。
func (s *scan) attachments(files []entry) error {
	bodies := map[string]string{}
	for _, f := range files {
		parts := strings.Split(f.name, "/")
		if f.regular && len(parts) == 5 && idValid(parts[3]) && idValid(parts[4]) {
			key := path.Join(path.Dir(f.name), strings.ToUpper(parts[4]))
			if _, exists := bodies[key]; exists {
				bodies[key] = ""
			} else {
				bodies[key] = parts[4]
			}
		}
	}
	for _, f := range files {
		ext := path.Ext(f.name)
		stem := strings.TrimSuffix(path.Base(f.name), ext)
		dir := path.Dir(f.name)
		id := bodies[path.Join(dir, strings.ToUpper(stem))]
		if (ext == ".def" || ext == ".icn") && idValid(stem) && id != "" {
			if s.summary.AttachmentSidecars == nil {
				s.summary.AttachmentSidecars = map[string]int{}
			}
			kind := "definition"
			if ext == ".icn" {
				kind = "icon"
			}
			s.summary.AttachmentSidecars[kind]++
			r := Record{Kind: kind, Path: f.name, ID: id, Parent: path.Base(dir)}
			if err := s.preserve(f, r, maxAttachment); err != nil {
				return err
			}
		} else if err := s.attachment(f); err != nil {
			return err
		}
	}
	return nil
}

func (s *scan) preserve(f entry, r Record, limit int64) error {
	r.Status = "inspected"
	if f.regular && f.size <= limit {
		if s.ring == nil {
			return s.emit(r)
		}
		if raw, err := s.v.read(f.name, limit); err == nil {
			r.Raw = raw
			r.Status = "preserved"
			return s.emit(r)
		}
	}
	r.Status = "failed"
	r.Notes = []string{r.Kind + "_unreadable"}
	return s.emit(r)
}

func (s *scan) attachment(f entry) error {
	s.summary.Attachments++
	parts := strings.Split(f.name, "/")
	r := Record{Kind: "attachment", Path: f.name, Status: "inspected"}
	if len(parts) == 5 && idValid(parts[3]) && idValid(parts[4]) {
		r.Parent = parts[3]
		r.ID = parts[4]
		if s.seen[strings.ToUpper(r.Parent)] != 1 {
			r.Notes = append(r.Notes, "attachment_parent_unresolved")
		}
	} else {
		r.Notes = append(r.Notes, "attachment_path_unknown")
	}
	if !f.regular || f.size > maxAttachment {
		r.Status = "failed"
		r.Notes = append(r.Notes, "attachment_unreadable")
		return s.emit(r)
	}
	if s.ring == nil {
		return s.emit(r)
	}
	raw, err := s.v.read(f.name, maxAttachment)
	if err != nil {
		r.Status = "failed"
		r.Notes = append(r.Notes, "attachment_unreadable")
		return s.emit(r)
	}
	r.Raw = raw
	r.Status = "preserved"
	s.summary.Preserved++
	// この封筒形式には認証タグがない。パディングが一致しても復号候補にとどめる。
	if key := s.parentKey[strings.ToUpper(r.Parent)]; key != nil && bytes.HasPrefix(raw, []byte("Salted__")) {
		if plain, err := decryptBody(raw, key); err == nil {
			defer clear(plain)
			r.Candidate = plain
			r.Status = "candidate"
			s.summary.Candidates++
		}
	}
	r.Notes = append(r.Notes, "attachment_needs_verification")
	return s.emit(r)
}

// Run は物理ファイルを個別に処理する。nil のパスワードは構造検査を表す。
func (v *Vault) Run(password []byte, sink Sink) (Summary, error) {
	s := &scan{v: v, sink: sink, index: map[string]*bool{}, seen: map[string]int{}, parentKey: map[string][]byte{}}
	s.summary.Issues = map[string]int{}
	s.summary.Skipped = map[string]int{}
	raw, err := v.read(keysName, 1<<20)
	var ring *keyring
	if err == nil {
		ring, err = loadKeys(raw, password)
	} else if _, statErr := v.root.Lstat(keysName); errors.Is(statErr, fs.ErrNotExist) {
		err = keyProblem("key_file_missing")
	} else {
		err = keyProblem("key_file_unreadable")
	}
	if err != nil {
		if password != nil {
			return s.summary, err
		}
		s.summary.Issues["keys_invalid_or_missing"]++
		var reason keyProblem
		if errors.As(err, &reason) {
			s.summary.KeyDiagnostic = string(reason)
		}
	} else {
		defer ring.clear()
		if password != nil {
			s.ring = ring
			if err := s.emit(Record{Kind: "keyset", Path: keysName, Status: "preserved", Raw: raw}); err != nil {
				return s.summary, err
			}
		}
		if ring.issues > 0 {
			s.summary.Issues["key_list_anomalies"] = ring.issues
		}
	}
	for _, r := range v.problems {
		if err := s.emit(r); err != nil {
			return s.summary, err
		}
	}
	if err := s.readIndex(); err != nil {
		return s.summary, err
	}
	sort.Slice(v.files, func(i, j int) bool { return v.files[i].name < v.files[j].name })
	var attachments []entry
	for _, f := range v.files {
		s.summary.Files++
		if f.regular {
			s.summary.Bytes += f.size
		}
		var err error
		switch {
		case path.Dir(f.name) == dataDir && strings.HasSuffix(f.name, ".1password"):
			err = s.item(f)
		case strings.HasPrefix(f.name, "a/default/files/"):
			attachments = append(attachments, f)
		case f.name == "a" || f.name == "a/default" || f.name == "a/default/files":
			err = s.emit(issue(f.name, "attachment_directory_invalid"))
		case strings.HasPrefix(f.name, "data/") && !strings.HasPrefix(f.name, dataDir+"/") || strings.HasPrefix(f.name, "a/") && !strings.HasPrefix(f.name, "a/default/"):
			err = s.emit(issue(f.name, "unsupported_profile"))
		case !f.regular:
			err = s.emit(issue(f.name, "special_file_skipped"))
		case f.name == keysName || f.name == indexName: // 処理済み
		case strings.HasPrefix(f.name, "a/default/thumb/"):
			s.summary.Skipped["thumbnail"]++
		case strings.HasSuffix(f.name, ".icn"):
			s.summary.Skipped["icon"]++
		case strings.HasSuffix(f.name, ".def"):
			err = s.preserve(f, Record{Kind: "definition", Path: f.name}, maxItem)
		default:
			s.summary.Skipped["other"]++
		}
		if err != nil {
			return s.summary, err
		}
	}
	for id := range s.index {
		if s.seen[id] == 0 {
			r := issue(indexName, "indexed_item_missing")
			r.ID = id
			if err := s.emit(r); err != nil {
				return s.summary, err
			}
		}
	}
	err = s.attachments(attachments)
	return s.summary, err
}
