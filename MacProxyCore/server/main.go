package main

import (
	"io"
	"log"
	"net"

	"macproxycore/common"

	"github.com/hashicorp/yamux"
)

func main() {
	// Listen for incoming TCP connections from the Mac client
	listener, err := net.Listen("tcp", "0.0.0.0:8080")
	if err != nil {
		log.Fatalf("Error listening: %v", err)
	}
	log.Println("Server listening on 0.0.0.0:8080")

	for {
		conn, err := listener.Accept()
		if err != nil {
			log.Printf("Accept err: %v", err)
			continue
		}
		log.Printf("Accepted connection from %v", conn.RemoteAddr())

		// Wrap the connection with Yamux
		session, err := yamux.Server(conn, yamux.DefaultConfig())
		if err != nil {
			log.Printf("Yamux session err: %v", err)
			conn.Close()
			continue
		}

		go handleSession(session)
	}
}

func handleSession(session *yamux.Session) {
	for {
		stream, err := session.AcceptStream()
		if err != nil {
			if err != io.EOF {
				log.Printf("Accept stream err: %v", err)
			}
			return
		}
		go handleStream(stream)
	}
}

func handleStream(stream net.Conn) {
	defer stream.Close()

	// 1. Read the target address from our custom protocol
	addr, err := common.ReadAddress(stream)
	if err != nil {
		log.Printf("Read target address err: %v", err)
		return
	}
	log.Printf("Connecting to %s", addr)

	// 2. Connect to the real target
	outConn, err := net.Dial("tcp", addr)
	if err != nil {
		log.Printf("Dial target err: %v", err)
		return
	}
	defer outConn.Close()

	// 3. Bidirectional forward
	go common.Transfer(outConn, stream)
	common.Transfer(stream, outConn)
}
