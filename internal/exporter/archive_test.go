package exporter

import (
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"testing"
)

func TestInterruptedWrite(t *testing.T) {
	dest := t.TempDir()
	failure := errors.New("中断")
	err := Write(filepath.Join(dest, "backup.age"), func(fs.FileInfo) bool { return false }, []byte("架空の鍵"), func(w io.Writer) error {
		if _, err := io.WriteString(w, "架空の値"); err != nil {
			return err
		}
		return failure
	})
	files, readErr := os.ReadDir(dest)
	if !errors.Is(err, failure) || readErr != nil || len(files) != 0 {
		t.Fatal("中断時の後始末")
	}
}

func TestOutputPathWithLinkAndParent(t *testing.T) {
	dest := t.TempDir()
	parent := filepath.Join(dest, "outer")
	child := filepath.Join(parent, "inner")
	if err := os.MkdirAll(child, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(child, filepath.Join(dest, "alias")); err != nil {
		t.Fatal(err)
	}
	blocked, err := os.Stat(parent)
	if err != nil {
		t.Fatal(err)
	}
	err = Write(dest+"/alias/../x.age", func(info fs.FileInfo) bool { return os.SameFile(info, blocked) }, []byte("架空の鍵"), func(io.Writer) error { t.Fatal("入力に書き込み"); return nil })
	if !errors.Is(err, ErrOutput) {
		t.Fatal(err)
	}
}

func TestOutputRejectsKagitabaPartialName(t *testing.T) {
	dest := t.TempDir()
	for _, name := range []string{".kagitaba-00000000-0000-0000-0000-000000000000.partial", ".Kagitaba-x.PARTIAL"} {
		err := Write(filepath.Join(dest, name), func(fs.FileInfo) bool { return false }, []byte("架空の鍵"), func(io.Writer) error { t.Fatal("一時ファイルの名前に書き込み"); return nil })
		if !errors.Is(err, ErrOutput) {
			t.Fatal(name, err)
		}
	}
}
