package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"macproxycore/common"

	"github.com/hashicorp/yamux"
)

type Config struct {
	ServerAddress string   `json:"serverAddress"`
	Rules         []string `json:"rules"`
}

type LogEntry struct {
	Id        int    `json:"id"`
	Timestamp int64  `json:"timestamp"`
	Action    string `json:"action"`
	Target    string `json:"target"`
}

var (
	// Configuration
	currentConfig Config
	configMutex   sync.RWMutex
	configPath    = "/app/config.json"

	// Connection State
	yamuxSession *yamux.Session
	sessionMutex sync.Mutex

	// Logs in memory
	logs      []LogEntry
	logsMutex sync.Mutex
	logCounter int
)

func main() {
	log.Println("Starting MacProxy Client...")
	loadConfig()
	go watchConfig()

	// Start HTTP API for logs
	go startHTTPServer()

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

func startHTTPServer() {
	http.HandleFunc("/logs", func(w http.ResponseWriter, r *http.Request) {
		logsMutex.Lock()
		defer logsMutex.Unlock()
		w.Header().Set("Content-Type", "application/json")
		if logs == nil {
			w.Write([]byte("[]"))
			return
		}
		json.NewEncoder(w).Encode(logs)
	})

	log.Println("HTTP API listening on 0.0.0.0:1081")
	if err := http.ListenAndServe("0.0.0.0:1081", nil); err != nil {
		log.Printf("HTTP server error: %v", err)
	}
}

func loadConfig() {
	data, err := os.ReadFile(configPath)
	if err != nil {
		log.Printf("Config read error: %v", err)
		return
	}

	var newConfig Config
	if err := json.Unmarshal(data, &newConfig); err != nil {
		log.Printf("Config parse error: %v", err)
		return
	}

	configMutex.Lock()
	defer configMutex.Unlock()

	if newConfig.ServerAddress != currentConfig.ServerAddress {
		log.Printf("Server address updated to %s (was %s)", newConfig.ServerAddress, currentConfig.ServerAddress)
		sessionMutex.Lock()
		if yamuxSession != nil {
			log.Println("Closing old Yamux session due to address change")
			yamuxSession.Close()
			yamuxSession = nil
		}
		sessionMutex.Unlock()
	}

	if len(newConfig.Rules) != len(currentConfig.Rules) {
		log.Printf("Loaded %d routing rules: %v", len(newConfig.Rules), newConfig.Rules)
	}

	currentConfig = newConfig
}

func watchConfig() {
	for {
		time.Sleep(2 * time.Second)
		loadConfig()
	}
}

func addLog(target string, action string) {
	logsMutex.Lock()
	defer logsMutex.Unlock()
	
	logCounter++
	entry := LogEntry{
		Id:        logCounter,
		Timestamp: time.Now().Unix(),
		Action:    action,
		Target:    target,
	}
	
	logs = append([]LogEntry{entry}, logs...)
	if len(logs) > 100 {
		logs = logs[:100]
	}
}

func getSession() (*yamux.Session, error) {
	sessionMutex.Lock()
	defer sessionMutex.Unlock()

	if yamuxSession != nil && !yamuxSession.IsClosed() {
		return yamuxSession, nil
	}

	configMutex.RLock()
	addr := currentConfig.ServerAddress
	configMutex.RUnlock()

	if addr == "" {
		return nil, fmt.Errorf("server address is empty")
	}

	log.Printf("Establishing new Yamux session to %s...", addr)
	conn, err := net.DialTimeout("tcp", addr, 5*time.Second)
	if err != nil {
		return nil, fmt.Errorf("dial server failed: %v", err)
	}

	session, err := yamux.Client(conn, yamux.DefaultConfig())
	if err != nil {
		conn.Close()
		return nil, fmt.Errorf("yamux client setup failed: %v", err)
	}

	yamuxSession = session
	log.Println("Yamux session established successfully")
	return session, nil
}

func shouldProxy(target string) bool {
	configMutex.RLock()
	defer configMutex.RUnlock()

	host, _, err := net.SplitHostPort(target)
	if err != nil {
		host = target
	}
	host = strings.ToLower(strings.TrimSpace(host))

	for _, rule := range currentConfig.Rules {
		if rule == "" {
			continue
		}
		cleanRule := strings.ToLower(strings.TrimSpace(rule))
		// Support wildcard formats like *.google.com or .google.com
		cleanRule = strings.TrimPrefix(cleanRule, "*")
		cleanRule = strings.TrimPrefix(cleanRule, ".")

		// Precise matching: exact match or subdomain (starts with dot)
		if host == cleanRule || strings.HasSuffix(host, "."+cleanRule) {
			log.Printf("Rule MATCH: host %s matches rule %s -> Action: Proxy", host, cleanRule)
			return true
		}
	}
	// Default to Direct if no rules match
	return false
}

func handleSocks5Connection(clientConn net.Conn) {
	defer clientConn.Close()
	
	// Handshake
	buf := make([]byte, 2048)
	if _, err := io.ReadFull(clientConn, buf[:2]); err != nil {
		return
	}
	numMethods := int(buf[1])
	if _, err := io.ReadFull(clientConn, buf[:numMethods]); err != nil {
		return
	}
	clientConn.Write([]byte{0x05, 0x00})

	// Request
	if _, err := io.ReadFull(clientConn, buf[:4]); err != nil {
		return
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
		targetAddr = net.IP(buf[:4]).String()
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
		targetAddr = net.IP(buf[:16]).String()
		destType = common.AddrTypeIPv6
		destAddr = append([]byte(nil), buf[:16]...)
	default:
		return
	}

	if _, err := io.ReadFull(clientConn, buf[:2]); err != nil {
		return
	}
	port := binary.BigEndian.Uint16(buf[:2])
	targetWithPort := fmt.Sprintf("%s:%d", targetAddr, port)

	isProxy := shouldProxy(targetWithPort)
	action := "Proxy"
	if !isProxy {
		action = "Direct"
	}
	
	addLog(targetWithPort, action)
	log.Printf("[%s] %s", action, targetWithPort)

	if isProxy {
		session, err := getSession()
		if err != nil {
			log.Printf("Session err for %s: %v", targetWithPort, err)
			clientConn.Write([]byte{0x05, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})
			return
		}
		stream, err := session.OpenStream()
		if err != nil {
			log.Printf("Stream err for %s: %v", targetWithPort, err)
			clientConn.Write([]byte{0x05, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})
			return
		}
		defer stream.Close()

		common.WriteAddress(stream, destType, destAddr, port)
		clientConn.Write([]byte{0x05, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})
		
		go common.Transfer(stream, clientConn)
		common.Transfer(clientConn, stream)
	} else {
		directConn, err := net.DialTimeout("tcp", targetWithPort, 5*time.Second)
		if err != nil {
			log.Printf("Direct dial err for %s: %v", targetWithPort, err)
			clientConn.Write([]byte{0x05, 0x05, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})
			return
		}
		defer directConn.Close()
		clientConn.Write([]byte{0x05, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00})
		
		go common.Transfer(directConn, clientConn)
		common.Transfer(clientConn, directConn)
	}
}
