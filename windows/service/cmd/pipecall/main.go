//go:build windows

// pipecall: throwaway client for the smoke test. pipecall [-hold] (<method> [params JSON | @file])...
// -hold keeps the connection open after the last reply, as the app does, until it is killed.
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
	args := os.Args[1:]
	hold := args[0] == "-hold"
	if hold {
		args = args[1:]
	}
	conn, err := ipc.DialPipe(ipc.PipeName)
	if err != nil {
		fmt.Println("dial:", err)
		os.Exit(1)
	}
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(nil, 64<<20)
	scanner.Scan() // hello
	for id := 1; len(args) > 0; id++ {
		message := map[string]any{"id": id, "method": args[0]}
		args = args[1:]
		if len(args) > 0 && strings.ContainsAny(args[0][:1], "@{") {
			raw := []byte(args[0])
			if raw[0] == '@' {
				if raw, err = os.ReadFile(args[0][1:]); err != nil {
					panic(err)
				}
			}
			message["params"] = json.RawMessage(raw)
			args = args[1:]
		}
		line, err := json.Marshal(message)
		if err != nil {
			panic(err)
		}
		if _, err := conn.Write(append(line, '\n')); err != nil {
			panic(err)
		}
		for answered := false; !answered; {
			if !scanner.Scan() {
				fmt.Println("no reply", scanner.Err())
				os.Exit(1)
			}
			var reply struct {
				ID     *int            `json:"id"`
				Result json.RawMessage `json:"result"`
				Error  string          `json:"error"`
			}
			if json.Unmarshal(scanner.Bytes(), &reply) == nil && reply.ID != nil && *reply.ID == id {
				fmt.Println(string(reply.Result) + reply.Error)
				answered = true
			}
		}
	}
	for hold && scanner.Scan() {
	}
}
