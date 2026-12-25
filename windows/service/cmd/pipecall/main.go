//go:build windows

// pipecall: throwaway client for the smoke test. pipecall <method> [params JSON | @file]
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"wayfork/service/internal/ipc"
)

func main() {
	conn, err := ipc.DialPipe(ipc.PipeName)
	if err != nil {
		fmt.Println("dial:", err)
		os.Exit(1)
	}
	message := map[string]any{"id": 1, "method": os.Args[1]}
	if len(os.Args) > 2 {
		raw := []byte(os.Args[2])
		if strings.HasPrefix(os.Args[2], "@") {
			if raw, err = os.ReadFile(os.Args[2][1:]); err != nil {
				panic(err)
			}
		}
		message["params"] = json.RawMessage(raw)
	}
	line, err := json.Marshal(message)
	if err != nil {
		panic(err)
	}
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(nil, 64<<20)
	scanner.Scan() // hello
	if _, err := conn.Write(append(line, '\n')); err != nil {
		panic(err)
	}
	for scanner.Scan() {
		var reply struct {
			ID     *int            `json:"id"`
			Result json.RawMessage `json:"result"`
			Error  string          `json:"error"`
		}
		if json.Unmarshal(scanner.Bytes(), &reply) == nil && reply.ID != nil {
			fmt.Println(string(reply.Result) + reply.Error)
			return
		}
	}
	fmt.Println("no reply", scanner.Err())
	os.Exit(1)
}
