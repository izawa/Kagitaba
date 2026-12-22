//go:build darwin

package main

import (
	"bytes"
	"strings"
	"testing"

	"filippo.io/age"
)

// 復号用の鍵の2つの種類と、秘密鍵、公開鍵の先頭。
var keyKinds = []struct{ kind, secret, public string }{
	{"x25519", "AGE-SECRET-KEY-1", "age1"},
	{"pq", "AGE-SECRET-KEY-PQ-1", "age1pq1"},
}

func newPair(t *testing.T, kind int) (identity, recipient string) {
	t.Helper()
	k := keyKinds[kind]
	out, err := keyPair(nil, k.kind)
	if err != nil {
		t.Fatal(err)
	}
	identity, recipient, ok := strings.Cut(string(out), "\n")
	if !ok || !strings.HasPrefix(identity, k.secret) || !strings.HasPrefix(recipient, k.public) {
		t.Fatalf("unexpected pair %q", out)
	}
	return identity, recipient
}

func eachKind(t *testing.T, test func(t *testing.T, kind int)) {
	for i, k := range keyKinds {
		t.Run(k.kind, func(t *testing.T) { test(t, i) })
	}
}

func TestKeyPairDerivesRecipient(t *testing.T) {
	eachKind(t, func(t *testing.T, kind int) {
		identity, recipient := newPair(t, kind)
		// age-keygen の出力の形（注釈の行付き）からも同じ公開鍵が得られる。
		file := "# created: 2026-12-20T00:00:00+09:00\n# public key: " + recipient + "\n" + identity + "\n"
		for _, text := range []string{identity, file} {
			got, err := keyPair([]byte(text), "")
			if err != nil || string(got) != recipient {
				t.Fatalf("keyPair(%q) = %q, %v", text, got, err)
			}
		}
		other, _ := newPair(t, 0)
		for _, text := range []string{"not a key", recipient, identity + "\n" + other} {
			if _, err := keyPair([]byte(text), ""); err == nil {
				t.Fatalf("keyPair accepted %q", text)
			}
		}
	})
	for _, kind := range []string{"", "PQ", "scrypt"} {
		if _, err := keyPair(nil, kind); err == nil {
			t.Fatalf("keyPair generated a key of kind %q", kind)
		}
	}
}

func TestEncryptToEveryRecipient(t *testing.T) {
	eachKind(t, func(t *testing.T, kind int) {
		id1, r1 := newPair(t, kind)
		id2, r2 := newPair(t, kind)
		id3, _ := newPair(t, kind)
		id4, _ := newPair(t, 1-kind)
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
		for _, id := range []string{id3, id4} {
			if _, err := decryptWith(sealed, []byte(id)); err == nil {
				t.Fatal("a key outside the list opened the file")
			}
		}
	})
}

func TestEncryptToRejectsBadLists(t *testing.T) {
	eachKind(t, func(t *testing.T, kind int) {
		_, r1 := newPair(t, kind)
		_, other := newPair(t, 1-kind)
		for _, list := range []string{"", r1 + "\n" + r1, r1 + "\n", "age1invalid", "age1pq1invalid",
			strings.ToUpper(r1), strings.ToUpper(r1) + "\n" + r1, r1 + "\n" + other} {
			if _, err := encryptTo([]byte("x"), []byte(list)); err == nil {
				t.Fatalf("encryptTo accepted %q", list)
			}
		}
	})
}

func TestDecryptWithRejectsOtherStanzas(t *testing.T) {
	// パスフレーズ方式のファイルは、復号用の鍵で開かない。
	scrypt, err := encrypt([]byte("x"), []byte("fictional passphrase"))
	if err != nil {
		t.Fatal(err)
	}
	eachKind(t, func(t *testing.T, kind int) {
		identity, recipient := newPair(t, kind)
		if _, err := decryptWith(scrypt, []byte(identity)); err == nil {
			t.Fatal("opened a passphrase file")
		}
		// 鍵と同じ種類の区間に、ほかの方式の区間が混ざったファイルも開かない。
		r, err := parseRecipient(recipient)
		if err != nil {
			t.Fatal(err)
		}
		var labels []string
		if hybrid, ok := r.(age.RecipientWithLabels); ok {
			if _, labels, err = hybrid.WrapWithLabels(make([]byte, 16)); err != nil {
				t.Fatal(err)
			}
		}
		var buffer bytes.Buffer
		w, err := age.Encrypt(&buffer, r, otherRecipient{labels})
		if err != nil {
			t.Fatal(err)
		}
		w.Write([]byte("x"))
		w.Close()
		if _, err := decryptWith(buffer.Bytes(), []byte(identity)); err == nil {
			t.Fatal("opened a file with a foreign stanza")
		}
	})
}

type otherRecipient struct{ labels []string }

func (o otherRecipient) WrapWithLabels(fileKey []byte) ([]*age.Stanza, []string, error) {
	s, err := o.Wrap(fileKey)
	return s, o.labels, err
}

func (otherRecipient) Wrap(fileKey []byte) ([]*age.Stanza, error) {
	return []*age.Stanza{{Type: "fictional", Body: []byte("x")}}, nil
}

func TestPersonalItem(t *testing.T) {
	const details = `{"future":[123456789012345678901,0.12345678901234567890],"nested":{"a":1,"a":2}}`
	source := []byte(`{"kind":"item","status":"recovered","details":` + details +
		`,"id":"old","deleted":true,"source_base64":"x","path":"secret","future":true,"vault_title":"old","vault_url":"old","vault_login_origins":["old"]}`)
	const fields = `"id":"new","vault_title":"題名","vault_category":"type","at":123`
	const website = `,"vault_url":"https://a","vault_url_confirmed":true`
	const origins = `,"vault_login_origins":["https://b"]`
	for _, tc := range []struct{ extra, wantOrigins, wantWebsite string }{
		{"", "", ""},
		{`,"vault_url":"","vault_url_confirmed":true,"vault_login_origins":[]`, "", ""},
		{website, "", website},
		{origins, origins, ""},
		{website + origins, origins, website},
	} {
		request := []byte(`{` + fields + tc.extra + `,"details":{},"path":"x","candidate_base64":"x","ID":"other","unknown":1}`)
		got, err := personalItem(source, request)
		want := `{"details":` + details + `,"id":"new","kind":"item","status":"recovered","vault_category":"type","vault_created_at":123` +
			tc.wantOrigins + `,"vault_title":"題名","vault_updated_at":123` + tc.wantWebsite + "}"
		if err != nil || string(got) != want {
			t.Fatalf("personalItem(%s) = %s, %v", request, got, err)
		}
	}
}

func TestPersonalItemRejectsInvalidRows(t *testing.T) {
	const source = `{"kind":"item","status":"recovered","details":{}}`
	const request = `{"id":"new","vault_title":"","vault_category":"","at":1}`
	for _, bad := range []string{"null", "[]", "42", `"text"`} {
		if _, err := personalItem([]byte(strings.Replace(source, "{}", bad, 1)), []byte(request)); err != invalid {
			t.Fatalf("details %s: %v", bad, err)
		}
	}
	for _, tc := range []struct {
		row, req string
		want     error
	}{
		{strings.Replace(source, "item", "attachment", 1), request, invalid},
		{strings.Replace(source, "recovered", "failed", 1), request, invalid},
		{source + "{}", request, invalid},
		{source, request + "{}", invalid},
		{source[:len(source)-1] + `,"\u006bind":"item"}`, request, duplicate},
		{source, request[:len(request)-1] + `,"id":"other"}`, duplicate},
		{source, request[:len(request)-1] + `,"vault_url":"https://a"}`, invalid},
		{source, request[:len(request)-1] + `,"vault_login_origins":[null]}`, invalid},
		{source, strings.Replace(request, "1", "0", 1), invalid},
	} {
		if _, err := personalItem([]byte(tc.row), []byte(tc.req)); err != tc.want {
			t.Fatalf("personalItem(%s, %s): %v, want %v", tc.row, tc.req, err, tc.want)
		}
	}
}
