// Prints ML-KEM-1024 vectors made by Go's standard library, an independent
// implementation. Run: go run . > ../../test/vectors.json
package main

import (
	"crypto/mlkem"
	"crypto/mlkem/mlkemtest"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
)

func main() {
	var out []map[string]string
	for i := byte(0); i < 8; i++ {
		a := sha256.Sum256([]byte{'d', i})
		b := sha256.Sum256([]byte{'z', i})
		m := sha256.Sum256([]byte{'m', i})
		seed := append(a[:], b[:]...)
		dk, err := mlkem.NewDecapsulationKey1024(seed)
		if err != nil {
			panic(err)
		}
		ek := dk.EncapsulationKey()
		ss, ct, err := mlkemtest.Encapsulate1024(ek, m[:])
		if err != nil {
			panic(err)
		}
		out = append(out, map[string]string{
			"seed": hex.EncodeToString(seed), "m": hex.EncodeToString(m[:]),
			"pk": hex.EncodeToString(ek.Bytes()), "ct": hex.EncodeToString(ct),
			"ss": hex.EncodeToString(ss)})
	}
	json.NewEncoder(os.Stdout).Encode(out)
}
