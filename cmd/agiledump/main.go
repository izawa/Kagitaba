package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
	"time"

	"golang.org/x/term"
	"izawa.org/kagitaba/internal/exporter"
	"izawa.org/kagitaba/internal/keychain"
)

const usage = `使い方
  agiledump inspect <保管庫.agilekeychain>
  agiledump verify <保管庫.agilekeychain>
  agiledump dump <保管庫.agilekeychain> <新規ファイル.age>
  agiledump version
終了コード  0 正常、1 一部未確認・不一致、2 実行失敗`
const version = "0.1.0-dev"

func prompt(label string) ([]byte, error) {
	tty, err := os.OpenFile("/dev/tty", os.O_RDWR, 0)
	display := tty
	if err != nil {
		if !term.IsTerminal(int(os.Stdin.Fd())) {
			return nil, errors.New("パスワード入力には対話端末が必要です")
		}
		tty, display = os.Stdin, os.Stderr
	} else {
		defer tty.Close()
	}
	fd := int(tty.Fd())
	state, err := term.GetState(fd)
	if err != nil {
		return nil, errors.New("端末の状態を取得できません")
	}
	stop := make(chan os.Signal, 1)
	done := make(chan struct{})
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGQUIT, syscall.SIGTSTP)
	defer func() { signal.Stop(stop); close(done) }()
	go func() {
		select {
		case <-stop:
			term.Restore(fd, state)
			fmt.Fprintln(display)
			os.Exit(2)
		case <-done:
		}
	}()
	fmt.Fprint(display, label, " » ")
	pass, err := term.ReadPassword(fd)
	fmt.Fprintln(display)
	if err != nil || len(pass) == 0 {
		clear(pass)
		return nil, errors.New("パスワードを読み取れません")
	}
	return pass, nil
}

type header struct {
	Kind     string  `json:"kind"`
	Schema   int     `json:"schema"`
	Format   string  `json:"source_format"`
	Vault    string  `json:"source_path"`
	Profile  string  `json:"profile"`
	Exported string  `json:"exported_at"`
	Backup   *string `json:"backup_at"`
}

func run(args []string, out io.Writer, ask func(string) ([]byte, error)) (int, error) {
	if len(args) == 1 {
		switch args[0] {
		case "version":
			fmt.Fprintln(out, "AgileDump", version)
			return 0, nil
		case "help", "-h", "--help":
			fmt.Fprintln(out, usage)
			return 0, nil
		}
	}
	if !(len(args) == 2 && (args[0] == "inspect" || args[0] == "verify") || len(args) == 3 && args[0] == "dump") {
		return 2, errors.New(usage)
	}
	v, err := keychain.Open(args[1])
	if err != nil {
		return 2, err
	}
	defer v.Close()
	var pass []byte
	if args[0] != "inspect" {
		pass, err = ask("保管庫のマスターパスワード")
		if err != nil {
			return 2, err
		}
		defer clear(pass)
	}
	var result keychain.Summary
	if args[0] == "dump" {
		outputKey, err := ask("アーカイブに新しく設定するパスフレーズ")
		if err != nil {
			return 2, err
		}
		defer clear(outputKey)
		confirm, err := ask("アーカイブのパスフレーズをもう一度入力")
		if err != nil {
			return 2, err
		}
		match := bytes.Equal(confirm, outputKey)
		clear(confirm)
		if !match {
			return 2, errors.New("アーカイブのパスフレーズが一致しません")
		}
		err = exporter.Write(args[2], v.ContainsDir, outputKey, func(w io.Writer) error {
			enc := json.NewEncoder(w)
			if enc.Encode(header{"header", 2, "agilekeychain", v.Source, "default", time.Now().UTC().Format(time.RFC3339), nil}) != nil {
				return exporter.ErrWrite
			}
			result, err = v.Run(pass, func(r keychain.Record) error {
				if enc.Encode(r) != nil {
					return exporter.ErrWrite
				}
				return nil
			})
			if err != nil {
				return err
			}
			return enc.Encode(struct {
				Kind    string           `json:"kind"`
				Summary keychain.Summary `json:"summary"`
			}{"summary", result})
		})
		if err != nil {
			return 2, err
		}
	} else {
		result, err = v.Run(pass, nil)
		if err != nil {
			return 2, err
		}
	}
	if json.NewEncoder(out).Encode(result) != nil {
		return 2, errors.New("集計を書き込めません")
	}
	if len(result.Issues) > 0 {
		return 1, nil
	}
	return 0, nil
}

func main() {
	code, err := run(os.Args[1:], os.Stdout, prompt)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
	}
	os.Exit(code)
}
