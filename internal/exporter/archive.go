package exporter

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"filippo.io/age"
	"golang.org/x/sys/unix"
)

var ErrOutput = errors.New("保存先は保管庫の外にある書き込み可能なディレクトリと未使用のファイル名を指定してください")
var ErrWrite = errors.New("アーカイブの書き込みまたは読み戻しに失敗しました")

// 開いたディレクトリから実際の親をたどる。別名や大文字小文字には依存しない。
func outside(dir *os.File, containsDir func(fs.FileInfo) bool) bool {
	fd, err := unix.Dup(int(dir.Fd()))
	if err != nil {
		return false
	}
	current := os.NewFile(uintptr(fd), "")
	defer func() { current.Close() }()
	for {
		stat, err := current.Stat()
		if err != nil || containsDir(stat) {
			return false
		}
		fd, err := unix.Openat(int(current.Fd()), "..", unix.O_RDONLY|unix.O_DIRECTORY|unix.O_CLOEXEC, 0)
		if err != nil {
			return false
		}
		parent := os.NewFile(uintptr(fd), "")
		next, err := parent.Stat()
		if err != nil {
			parent.Close()
			return false
		}
		root := os.SameFile(stat, next)
		current.Close()
		current = parent
		if root {
			return true
		}
	}
}

// Write は暗号化した一時ファイルを復号し、ストリーム全体のハッシュを照合してから公開する。
func Write(name string, containsDir func(fs.FileInfo) bool, pass []byte, write func(io.Writer) error) error {
	parent, target := filepath.Split(name)
	// .kagitaba-…partial は Kagitaba が保存のたびに掃除する一時ファイルの名前なので、保管庫には使わない。
	lower := strings.ToLower(target)
	if target == "" || (strings.HasPrefix(lower, ".kagitaba-") && strings.HasSuffix(lower, ".partial")) {
		return ErrOutput
	}
	if parent == "" {
		parent = "."
	}
	dir, err := os.Open(parent)
	if err != nil {
		return ErrOutput
	}
	defer dir.Close()
	dirInfo, statErr := dir.Stat()
	if statErr != nil || !dirInfo.IsDir() || dirInfo.Mode().Perm()&0022 != 0 || !outside(dir, containsDir) {
		return ErrOutput
	}
	dfd := int(dir.Fd())

	var st unix.Stat_t
	if unix.Fstatat(dfd, target, &st, unix.AT_SYMLINK_NOFOLLOW) != unix.ENOENT {
		return ErrOutput
	}
	tmp := ".agiledump-" + rand.Text() + ".partial"
	fd, err := unix.Openat(dfd, tmp, unix.O_CREAT|unix.O_EXCL|unix.O_RDWR|unix.O_CLOEXEC|unix.O_NOFOLLOW, 0600)
	if err != nil {
		return ErrOutput
	}
	f := os.NewFile(uintptr(fd), "")
	defer f.Close()
	cleanup := true
	defer func() {
		if cleanup {
			unix.Unlinkat(dfd, tmp, 0)
		}
	}()
	if f.Chmod(0600) != nil {
		return ErrWrite
	}
	recipient, err := age.NewScryptRecipient(string(pass))
	if err != nil {
		return ErrWrite
	}
	enc, err := age.Encrypt(f, recipient)
	if err != nil {
		return ErrWrite
	}
	want := sha256.New()
	if err = write(io.MultiWriter(enc, want)); err != nil {
		return err
	}
	if enc.Close() != nil || f.Sync() != nil {
		return ErrWrite
	}
	if _, err = f.Seek(0, io.SeekStart); err != nil {
		return ErrWrite
	}
	identity, err := age.NewScryptIdentity(string(pass))
	if err != nil {
		return ErrWrite
	}
	dec, err := age.Decrypt(f, identity)
	if err != nil {
		return ErrWrite
	}
	got := sha256.New()
	if _, err = io.Copy(got, dec); err != nil || !bytes.Equal(got.Sum(nil), want.Sum(nil)) {
		return ErrWrite
	}
	if !outside(dir, containsDir) || unix.Linkat(dfd, tmp, dfd, target, 0) != nil {
		return ErrOutput
	}
	if unix.Unlinkat(dfd, tmp, 0) != nil {
		return errors.New("アーカイブを作成しましたが、一時名を削除できません")
	}
	cleanup = false
	if dir.Sync() != nil {
		return errors.New("アーカイブを作成しましたが、保存先ディレクトリの同期に失敗しました")
	}
	return nil
}
