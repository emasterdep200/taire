package config

import (
	"os"
	"path/filepath"
	"testing"
)

func TestLoadMergesAndDetects(t *testing.T) {
	data := t.TempDir()
	t.Setenv("XDG_DATA_HOME", data)
	t.Setenv("LOCALAPPDATA", "")
	models := filepath.Join(data, appDir, "whisper", "models")
	bin := filepath.Join(data, appDir, "whisper", "bin")
	os.MkdirAll(models, 0o755)
	os.MkdirAll(bin, 0o755)
	os.WriteFile(filepath.Join(models, "ggml-base.en.bin"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(models, "ggml-base-q5_1.bin"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(bin, "whisper-server"), []byte("x"), 0o755)

	cfgFile := filepath.Join(t.TempDir(), "config.json")
	os.WriteFile(cfgFile, []byte(`{"stt":{"language":"en","threads":3}}`), 0o644)

	c, err := Load(cfgFile)
	if err != nil {
		t.Fatal(err)
	}
	if c.STT.Language != "en" || c.STT.Threads != 3 || c.STT.MaxSeconds != 120 {
		t.Fatalf("merge: %+v", c.STT)
	}
	if filepath.Base(c.STT.ModelPath) != "ggml-base-q5_1.bin" {
		t.Fatalf("model: %s", c.STT.ModelPath)
	}
	if c.STT.ServerPath != filepath.Join(bin, "whisper-server") {
		t.Fatalf("server: %s", c.STT.ServerPath)
	}
}

func TestMissingFileUsesDefaults(t *testing.T) {
	t.Setenv("XDG_DATA_HOME", t.TempDir())
	c, err := Load(filepath.Join(t.TempDir(), "nope.json"))
	if err != nil || c.STT.Language != "es" {
		t.Fatalf("%v %+v", err, c.STT)
	}
}
