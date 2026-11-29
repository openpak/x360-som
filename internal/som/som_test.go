package som

import (
	"bytes"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha1"
	"encoding/binary"
	"encoding/hex"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestManifest(t *testing.T) {
	key, _ := rsa.GenerateKey(rand.Reader, 2048)
	data := []byte("chunk")
	files := []File{{Name: "Dash.Social.lex", Data: data, ID: sha1.Sum(data)}}
	m, rev, err := BuildManifest(files, 0, true, key)
	if err != nil {
		t.Fatal(err)
	}
	if string(m[:4]) != "XMNP" || string(m[0x138:0x13c]) != "xonm" {
		t.Fatal("magic")
	}
	b := m[0x138:]
	sum := sha1.Sum(b)
	if string(m[0x24:0x38]) != string(sum[:]) || binary.BigEndian.Uint32(b[4:]) != uint32(len(b)) {
		t.Fatal("body sha1 or signed length")
	}
	if err := rsa.VerifyPKCS1v15(&key.PublicKey, crypto.SHA1, sum[:], m[0x38:0x138]); err != nil {
		t.Fatal(err)
	}
	if binary.BigEndian.Uint32(b[0x10:]) != 3 || binary.BigEndian.Uint64(b[0x18:]) != rev || binary.BigEndian.Uint32(b[0x28:]) != 0x30 || binary.BigEndian.Uint32(b[0x30:]) != 1 {
		t.Fatal("body header")
	}
	e := b[0x34:]
	off := binary.BigEndian.Uint32(e[0x1c:])
	if binary.BigEndian.Uint32(e[0x18:]) != 3 || string(e[0x38:0x4c]) != string(files[0].ID[:]) || binary.BigEndian.Uint16(b[off:]) != 16 || binary.BigEndian.Uint32(e[0x00:]) != off || string(b[off+2:off+17]) != "Dash.Social.lex" || b[off+17] != 0 {
		t.Fatal("entry")
	}
	if len(URLID(files[0].ID)) != 40 {
		t.Fatal("url id")
	}
}

func TestServe(t *testing.T) {
	key, _ := rsa.GenerateKey(rand.Reader, 2048)
	data := []byte("chunk")
	files := []File{{Name: "Dash.Social.lex", Data: data, ID: sha1.Sum(data)}}
	m, rev, _ := BuildManifest(files, 0, true, key)
	ts := httptest.NewServer(&Server{Log: slog.New(slog.NewTextHandler(io.Discard, nil)), Manifest: m, Rev: rev, Files: files})
	defer ts.Close()
	get := func(p, inm string) *http.Response {
		req, _ := http.NewRequest("GET", ts.URL+p, nil)
		if inm != "" {
			req.Header.Set("If-None-Match", inm)
		}
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		return r
	}
	p := "/fffe07d1/files/" + URLID(files[0].ID) + "/Dash.Social.lex"
	r := get(p, "")
	b, _ := io.ReadAll(r.Body)
	if r.StatusCode != 200 || string(b) != "chunk" || r.Header.Get("ETag") == "" {
		t.Fatal(r.StatusCode, string(b))
	}
	if r := get(p, r.Header.Get("ETag")); r.StatusCode != 304 {
		t.Fatal(r.StatusCode)
	}
	if r := get("/fffe07d1/files/00/x", ""); r.StatusCode != 404 {
		t.Fatal(r.StatusCode)
	}
	r = get("/fffe07d1/manifests/0000000000000001/system.online.manifest", "")
	b, _ = io.ReadAll(r.Body)
	if r.StatusCode != 200 || string(b) != string(m) {
		t.Fatal(r.StatusCode)
	}
}

func TestLoadDirAndContentExplorerManifest(t *testing.T) {
	files, err := LoadDir(filepath.Join("..", "..", "modules"))
	if err != nil {
		t.Fatalf("LoadDir(modules): %v", err)
	}

	var ceFile *File
	var socialFile *File
	luaBEHdr := []byte{0x1b, 'L', 'u', 'a', 'Q', 0x00, 0x00, 0x04, 0x04, 0x04, 0x08, 0x00}
	for i := range files {
		f := &files[i]
		if len(f.Data) < len(luaBEHdr) || !bytes.Equal(f.Data[:len(luaBEHdr)], luaBEHdr) {
			t.Fatalf("%s: expected 12-byte Xbox 360 Lua 5.1 BE header, got %x", f.Name, f.Data[:min(len(f.Data), 12)])
		}
		if sum := sha1.Sum(f.Data); f.ID != sum {
			t.Fatalf("%s: file ID mismatch", f.Name)
		}
		switch f.Name {
		case "Dash.MP.ContentExplorer.lex":
			ceFile = f
		case "Dash.Social.lex":
			socialFile = f
		}
	}
	if ceFile == nil {
		t.Fatal("Dash.MP.ContentExplorer.lex not loaded from modules/")
	}
	if socialFile == nil {
		t.Fatal("Dash.Social.lex not loaded from modules/")
	}

	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	m, rev, err := BuildManifest(files, 0, true, key)
	if err != nil {
		t.Fatalf("BuildManifest: %v", err)
	}

	// Verify XMNP container and RSA-2048 SHA-1 signature over xonm body.
	if string(m[:4]) != "XMNP" || string(m[0x138:0x13c]) != "xonm" {
		t.Fatal("unexpected manifest container or body magic")
	}
	b := m[0x138:]
	bodySum := sha1.Sum(b)
	if !bytes.Equal(m[0x24:0x38], bodySum[:]) || binary.BigEndian.Uint32(b[4:]) != uint32(len(b)) {
		t.Fatal("manifest body digest or signed length mismatch")
	}
	if err := rsa.VerifyPKCS1v15(&key.PublicKey, crypto.SHA1, bodySum[:], m[0x38:0x138]); err != nil {
		t.Fatalf("manifest RSA signature invalid: %v", err)
	}

	entryTable := binary.BigEndian.Uint32(b[0x28:])
	entryCount := int(binary.BigEndian.Uint32(b[entryTable:]))
	if entryCount != len(files) {
		t.Fatalf("manifest entry count = %d, want %d", entryCount, len(files))
	}

	foundCE := false
	for i := 0; i < entryCount; i++ {
		e := b[int(entryTable)+4+i*entryLen:]
		lookupOff := binary.BigEndian.Uint32(e[0x00:])
		nameOff := binary.BigEndian.Uint32(e[0x1c:])
		dispOff := binary.BigEndian.Uint32(e[0x20:])
		if lookupOff != nameOff || nameOff != dispOff {
			t.Fatalf("entry %d string offsets inconsistent: lookup=%d name=%d disp=%d", i, lookupOff, nameOff, dispOff)
		}
		strLen := int(binary.BigEndian.Uint16(b[nameOff:]))
		if strLen < 2 || int(nameOff)+2+strLen > len(b) || b[int(nameOff)+2+strLen-1] != 0 {
			t.Fatalf("entry %d invalid NUL-terminated string (len=%d)", i, strLen)
		}
		name := string(b[int(nameOff)+2 : int(nameOff)+2+strLen-1])
		if name == "Dash.MP.ContentExplorer.lex" {
			foundCE = true
			if binary.BigEndian.Uint64(e[0x04:]) != 1 || binary.BigEndian.Uint32(e[0x14:]) != 0 || binary.BigEndian.Uint32(e[0x18:]) != 3 {
				t.Fatalf("Dash.MP.ContentExplorer.lex entry header fields invalid")
			}
			if !bytes.Equal(e[0x24:0x38], ceFile.ID[:]) || !bytes.Equal(e[0x38:0x4c], ceFile.ID[:]) {
				t.Fatalf("Dash.MP.ContentExplorer.lex digest mismatch in manifest entry")
			}
		}
	}
	if !foundCE {
		t.Fatal("Dash.MP.ContentExplorer.lex entry missing from system.online.manifest")
	}

	urlID := URLID(ceFile.ID)
	wantHex := strings.ToUpper(hex.EncodeToString(ceFile.ID[:]))
	if len(urlID) != 40 || urlID != wantHex {
		t.Fatalf("URLID = %q, want %q", urlID, wantHex)
	}

	srv := &Server{
		Log:      slog.New(slog.NewTextHandler(io.Discard, nil)),
		Manifest: m,
		Rev:      rev,
		Files:    files,
	}
	ts := httptest.NewServer(srv)
	defer ts.Close()

	// Fetch manifest at its auto SOMRevision.
	manifestURL := ts.URL + "/fffe07d1/manifests/" + srv.RevHex() + "/system.online.manifest"
	resp, err := http.Get(manifestURL)
	if err != nil {
		t.Fatal(err)
	}
	gotManifest, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !bytes.Equal(gotManifest, m) {
		t.Fatalf("manifest GET status=%d len=%d want len=%d", resp.StatusCode, len(gotManifest), len(m))
	}

	// Fetch Dash.MP.ContentExplorer.lex by exact case and lowercase (XAM lookup is case-insensitive).
	for _, reqName := range []string{"Dash.MP.ContentExplorer.lex", "dash.mp.contentexplorer.lex"} {
		fileURL := ts.URL + "/fffe07d1/files/" + urlID + "/" + reqName
		resp, err := http.Get(fileURL)
		if err != nil {
			t.Fatal(err)
		}
		gotBytes, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("GET %s status=%d, want 200", fileURL, resp.StatusCode)
		}
		if len(gotBytes) != len(ceFile.Data) || !bytes.Equal(gotBytes, ceFile.Data) {
			t.Fatalf("GET %s returned %d bytes, want %d exact .lex bytes", fileURL, len(gotBytes), len(ceFile.Data))
		}
		wantETag := `"` + hex.EncodeToString(ceFile.ID[:]) + `"`
		if gotETag := resp.Header.Get("ETag"); gotETag != wantETag {
			t.Fatalf("GET %s ETag=%q, want %q", fileURL, gotETag, wantETag)
		}

		// Conditional GET should return 304 Not Modified.
		req, _ := http.NewRequest(http.MethodGet, fileURL, nil)
		req.Header.Set("If-None-Match", wantETag)
		condResp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		condResp.Body.Close()
		if condResp.StatusCode != http.StatusNotModified {
			t.Fatalf("conditional GET %s status=%d, want 304", fileURL, condResp.StatusCode)
		}
	}

	// Wrong digest must 404.
	badResp, err := http.Get(ts.URL + "/fffe07d1/files/" + strings.Repeat("0", 40) + "/Dash.MP.ContentExplorer.lex")
	if err != nil {
		t.Fatal(err)
	}
	badResp.Body.Close()
	if badResp.StatusCode != http.StatusNotFound {
		t.Fatalf("wrong digest GET status=%d, want 404", badResp.StatusCode)
	}

	t.Logf("SOMRevision=%s Dash.MP.ContentExplorer.lex size=%d urlID=%s", srv.RevHex(), len(ceFile.Data), urlID)
}
