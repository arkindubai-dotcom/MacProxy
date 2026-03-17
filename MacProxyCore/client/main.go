package main

import (
	"encoding/binary"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"time"

	"macproxycore/common"

	"github.com/hashicorp/yamux"
)

var (
	// Keep a global connection and session to the Yamux server
	serverConn    net.Conn
	yamuxSession  *yamux.Session
	sessionMutex  sync.Mutex
	serverAddress = "host.docker.internal:8080" // When running in docker, connect to host (or the server container directly)
)

func main() {
	// 1. Start a local SOCKS5 server for testing
	listener, err := net.Listen("tcp", "0.0.0.0:1080")
	if err != nil {
		log.Fatalf("Error starting SOCKS5: %v", err)
	}
	log.Println("SOCKS5 client listening on 0.0.0.0:1080")

	for {
		clientConn, err := listener.Accept()
		if err != nil {
			log.Printf("Accept err: %v", err)
			continue
		}
		go handleSocks5Connection(clientConn)
	}
}

// Ensure we have a valid Yamux session to the server
func getSession() (*yamux.Session, error) {
	sessionMutex.Lock()
	defer sessionMutex.Unlock()

	if yamuxSession != nil && !yamuxSession.IsClosed() {
		return yamuxSession, nil
	}

	// Session is nil or closed, reconnect
	log.Printf("Connecting to server at %s...", serverAddress)
	conn, err := net.DialTimeout("tcp", serverAddress, 5*time.Second)
	if err != nil {
		return nil, fmt.Errorf("dial server error: %v", err)
	}

	session, err := yamux.Client(conn, yamux.DefaultConfig())
	if err != nil {
		conn.Close()
		return nil, fmt.Errorf("yamux client error: %v", err)
	}

	serverConn = conn
	yamuxSession = session
	log.Println("Successfully connected and established Yamux session")
	return session, nil
}

func handleSocks5Connection(clientConn net.Conn) {
	defer clientConn.Close()

	// 1. SOCKS5 Handshake (minimal implementation for testing)
	buf := make([]byte, 256)
	if _, err := io.ReadFull(clientConn, buf[:2]); err != nil {
		return
	}
	if buf[0] != 0x05 {
		return // Not SOCKS5
	}
	numMethods := int(buf[1])
	if _, err := io.ReadFull(clientConn, buf[:numMethods]); err != nil {
		return
	}
	// Reply: No authentication required
	clientConn.Write([]byte{0x05, 0x00})

	// 2. Read SOCKS5 Request
	if _, err := io.ReadFull(clientConn, buf[:4]); err != nil {
		return
	}
	if buf[0] != 0x05 || buf[1] != 0x01 {
		return // Only support CONNECT command
	}

	addrType := buf[3]
	var targetAddr string
	var destType byte
	var destAddr []byte

	switch addrType {
	case 0x01: // IPv4
		if _, err := io.ReadFull(clientConn, buf[:4]); err != nil {
			return
		}
		targetAddr = fmt.Sprintf("%d.%d.%d.%d", buf[0], buf[1], buf[2], buf[3])
		destType = common.AddrTypeIPv4
		destAddr = append([]byte(nil), buf[:4]...)
	case 0x03: // Domain
		if _, err := io.ReadFull(clientConn, buf[:1]); err != nil {
			return
		}
		domainLen := int(buf[0])
		if _, err := io.ReadFull(clientConn, buf[:domainLen]); err != nil {
			return
		}
		targetAddr = string(buf[:domainLen])
		destType = common.AddrTypeDomain
		destAddr = append([]byte{byte(domainLen)}, buf[:domainLen]...)
	case 0x04: // IPv6
		if _, err := io.ReadFull(clientConn, buf[:16]); err != nil {
			return
		}
		destType = common.AddrTypeIPv6
		destAddr = append([]byte(nil), buf[:16]...)
		// Simplistic log formatting for IPv6
		targetAddr = "IPv6Address"
	default:
		return
	}

	// Port
	if _, err := io.ReadFull(clientConn, buf[:2]); err != nil {
		return
	}
	port := binary.BigEndian.Uint16(buf[:2])
	targetAddr = fmt.Sprintf("%s:%d", targetAddr, port)
	log.Printf("SOCKS5 requesting target: %s", targetAddr)

	// SOCKS5 success reply
	clientConn.Write([]byte{0x05, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})

	// 3. Open Yamux stream to server
	session, err := getSession()
	if err != nil {
		log.Printf("Failed to get session: %v", err)
		return
	}

	stream, err := session.OpenStream()
	if err != nil {
		log.Printf("Failed to open stream: %v", err)
		// Try to force reconnect next time by closing broken session
		yamuxSession.Close()
		return
	}
	defer stream.Close()

	// 4. Send our custom header format
	if err := common.WriteAddress(stream, destType, destAddr, port); err != nil {
		log.Printf("Failed to write proxy header: %v", err)
		return
	}

	// 5. Bidirectional copy
	go common.Transfer(stream, clientConn)
	common.Transfer(clientConn, stream)
}
