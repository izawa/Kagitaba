//go:build darwin

package main

import (
	"bytes"
	"strings"
	"testing"

	"filippo.io/age"
)

func newPair(t *testing.T) (identity, recipient string) {
	t.Helper()
	out, err := keyPair(nil)
	if err != nil {
		t.Fatal(err)
	}
	identity, recipient, ok := strings.Cut(string(out), "\n")
	if !ok || !strings.HasPrefix(identity, "AGE-SECRET-KEY-1") || !strings.HasPrefix(recipient, "age1") {
		t.Fatalf("unexpected pair %q", out)
	}
	return identity, recipient
}

func TestKeyPairDerivesRecipient(t *testing.T) {
	identity, recipient := newPair(t)
	// age-keygen の出力の形（注釈の行付き）からも同じ公開鍵が得られる。
	file := "# created: 2026-12-20T00:00:00+09:00\n# public key: " + recipient + "\n" + identity + "\n"
	for _, text := range []string{identity, file} {
		got, err := keyPair([]byte(text))
		if err != nil || string(got) != recipient {
			t.Fatalf("keyPair(%q) = %q, %v", text, got, err)
		}
	}
	other, _ := newPair(t)
	for _, text := range []string{"not a key", recipient, identity + "\n" + other} {
		if _, err := keyPair([]byte(text)); err == nil {
			t.Fatalf("keyPair accepted %q", text)
		}
	}
}

func TestEncryptToEveryRecipient(t *testing.T) {
	id1, r1 := newPair(t)
	id2, r2 := newPair(t)
	id3, _ := newPair(t)
	plain := []byte("{\"kind\":\"header\",\"schema\":3}\n")
	sealed, err := encryptTo(plain, []byte(r1+"\n"+r2))
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{id1, id2} {
		got, err := decryptWith(sealed, []byte(id))
		if err != nil || !bytes.Equal(got, plain) {
			t.Fatalf("decryptWith = %q, %v", got, err)
		}
	}
	if _, err := decryptWith(sealed, []byte(id3)); err == nil {
		t.Fatal("a key outside the list opened the file")
	}
}

func TestEncryptToRejectsBadLists(t *testing.T) {
	_, r1 := newPair(t)
	for _, list := range []string{"", r1 + "\n" + r1, r1 + "\n", "age1invalid", strings.ToUpper(r1) + "\n" + r1} {
		if _, err := encryptTo([]byte("x"), []byte(list)); err == nil {
			t.Fatalf("encryptTo accepted %q", list)
		}
	}
}

func TestDecryptWithRejectsOtherStanzas(t *testing.T) {
	identity, recipient := newPair(t)
	// パスフレーズ方式のファイルは、X25519 の鍵で開かない。
	scrypt, err := encrypt([]byte("x"), []byte("fictional passphrase"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := decryptWith(scrypt, []byte(identity)); err == nil {
		t.Fatal("opened a passphrase file")
	}
	// X25519 の区間に、ほかの方式の区間が混ざったファイルも開かない。
	r, err := age.ParseX25519Recipient(recipient)
	if err != nil {
		t.Fatal(err)
	}
	var buffer bytes.Buffer
	w, err := age.Encrypt(&buffer, r, otherRecipient{})
	if err != nil {
		t.Fatal(err)
	}
	w.Write([]byte("x"))
	w.Close()
	if _, err := decryptWith(buffer.Bytes(), []byte(identity)); err == nil {
		t.Fatal("opened a file with a foreign stanza")
	}
}

type otherRecipient struct{}

func (otherRecipient) Wrap(fileKey []byte) ([]*age.Stanza, error) {
	return []*age.Stanza{{Type: "fictional", Body: []byte("x")}}, nil
}
