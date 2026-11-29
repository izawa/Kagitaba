package keychain

import (
	"errors"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
	"syscall"
)

const (
	dataDir       = "data/default"
	keysName      = dataDir + "/encryptionKeys.js"
	indexName     = dataDir + "/contents.js"
	maxEntries    = 100_000
	maxItem       = 8 << 20
	maxAttachment = 64 << 20
)

var errInput = errors.New("入力形式、読み取り権限、または入力サイズを確認してください")

type Vault struct {
	root        *os.Root
	Source      string
	directories map[[2]uint64]bool
	files       []entry
	problems    []Record
}

type entry struct {
	name    string
	size    int64
	regular bool
}

func Open(name string) (*Vault, error) {
	parent, base := filepath.Split(strings.TrimRight(name, "/"))
	if parent == "" {
		parent = "."
	}
	if !strings.EqualFold(filepath.Ext(base), ".agilekeychain") {
		return nil, errInput
	}
	resolved, err := filepath.EvalSymlinks(parent)
	if err != nil {
		return nil, errInput
	}
	abs, err := filepath.Abs(filepath.Join(resolved, base))
	if err != nil {
		return nil, errInput
	}
	stat, err := os.Lstat(abs)
	if err != nil || !stat.IsDir() {
		return nil, errInput
	}
	root, err := os.OpenRoot(abs)
	if err != nil {
		return nil, errInput
	}
	opened, err := root.Stat(".")
	if err != nil || !os.SameFile(stat, opened) {
		root.Close()
		return nil, errInput
	}
	v := &Vault{root: root, Source: abs, directories: map[[2]uint64]bool{}}
	v.directories[dirID(opened)] = true
	for _, dir := range []string{"data", dataDir} {
		fi, err := root.Lstat(dir)
		if err != nil || !fi.IsDir() {
			root.Close()
			return nil, errInput
		}
	}
	count := 0
	if err := v.walk(".", &count, 0); err != nil {
		root.Close()
		return nil, err
	}
	return v, nil
}

func (v *Vault) walk(dir string, count *int, depth int) error {
	if depth > 16 {
		return errInput
	}
	f, err := v.root.OpenFile(dir, os.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		v.problems = append(v.problems, issue(dir, "directory_unreadable"))
		return nil
	}
	defer f.Close()
	for {
		batch, err := f.ReadDir(128)
		for _, de := range batch {
			(*count)++
			if *count > maxEntries {
				return errInput
			}
			name := path.Join(dir, de.Name())
			fi, e := v.root.Lstat(name)
			if e != nil {
				v.problems = append(v.problems, issue(name, "unreadable"))
				continue
			}
			if fi.IsDir() {
				v.directories[dirID(fi)] = true
				if e := v.walk(name, count, depth+1); e != nil {
					return e
				}
			} else {
				v.files = append(v.files, entry{name, fi.Size(), fi.Mode().IsRegular()})
			}
		}
		if err == io.EOF {
			return nil
		}
		if err != nil {
			v.problems = append(v.problems, issue(dir, "directory_unreadable"))
			return nil
		}
	}
}

func (v *Vault) read(name string, limit int64) ([]byte, error) {
	info, err := v.root.Lstat(name)
	if err != nil || !info.Mode().IsRegular() || info.Size() > limit {
		return nil, errInput
	}
	f, err := v.root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, errInput
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) || !opened.Mode().IsRegular() {
		return nil, errInput
	}
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || int64(len(b)) > limit || int64(len(b)) != info.Size() {
		return nil, errInput
	}
	return b, nil
}

func dirID(info fs.FileInfo) [2]uint64 {
	stat := info.Sys().(*syscall.Stat_t)
	return [2]uint64{uint64(stat.Dev), uint64(stat.Ino)}
}
func (v *Vault) ContainsDir(info fs.FileInfo) bool { return v.directories[dirID(info)] }
func (v *Vault) Close() error                      { return v.root.Close() }
