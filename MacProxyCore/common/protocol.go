package common

import (
	"encoding/binary"
	"fmt"
	"io"
)

// AddrFamily defined the address type
const (
	AddrTypeIPv4   = 1 // 4 bytes IP
	AddrTypeDomain = 3 // 1 byte length + domain name
	AddrTypeIPv6   = 4 // 16 bytes IP
)

// ReadAddress reads our custom target address header from the stream
func ReadAddress(reader io.Reader) (string, error) {
	// Read address type (1 byte)
	addrTypeBuf := make([]byte, 1)
	if _, err := io.ReadFull(reader, addrTypeBuf); err != nil {
		return "", fmt.Errorf("read address type error: %v", err)
	}

	var host string
	addrType := addrTypeBuf[0]

	switch addrType {
	case AddrTypeIPv4:
		ipBuf := make([]byte, 4)
		if _, err := io.ReadFull(reader, ipBuf); err != nil {
			return "", fmt.Errorf("read ipv4 error: %v", err)
		}
		host = fmt.Sprintf("%d.%d.%d.%d", ipBuf[0], ipBuf[1], ipBuf[2], ipBuf[3])

	case AddrTypeDomain:
		lenBuf := make([]byte, 1)
		if _, err := io.ReadFull(reader, lenBuf); err != nil {
			return "", fmt.Errorf("read domain length error: %v", err)
		}
		domainLen := int(lenBuf[0])
		domainBuf := make([]byte, domainLen)
		if _, err := io.ReadFull(reader, domainBuf); err != nil {
			return "", fmt.Errorf("read domain error: %v", err)
		}
		host = string(domainBuf)

	case AddrTypeIPv6:
		ipBuf := make([]byte, 16)
		if _, err := io.ReadFull(reader, ipBuf); err != nil {
			return "", fmt.Errorf("read ipv6 error: %v", err)
		}
		// Simply format as IPv6
		host = fmt.Sprintf("[%02x%02x:%02x%02x:%02x%02x:%02x%02x:%02x%02x:%02x%02x:%02x%02x:%02x%02x]",
			ipBuf[0], ipBuf[1], ipBuf[2], ipBuf[3],
			ipBuf[4], ipBuf[5], ipBuf[6], ipBuf[7],
			ipBuf[8], ipBuf[9], ipBuf[10], ipBuf[11],
			ipBuf[12], ipBuf[13], ipBuf[14], ipBuf[15])
	default:
		return "", fmt.Errorf("unknown address type: %d", addrType)
	}

	// Read port (2 bytes)
	portBuf := make([]byte, 2)
	if _, err := io.ReadFull(reader, portBuf); err != nil {
		return "", fmt.Errorf("read port error: %v", err)
	}
	port := binary.BigEndian.Uint16(portBuf)

	return fmt.Sprintf("%s:%d", host, port), nil
}

// WriteAddress writes our custom target address header to the stream
func WriteAddress(writer io.Writer, addrType byte, addr []byte, port uint16) error {
	reqBuf := make([]byte, 0, 1+len(addr)+2)
	reqBuf = append(reqBuf, addrType)
	reqBuf = append(reqBuf, addr...)

	portBuf := make([]byte, 2)
	binary.BigEndian.PutUint16(portBuf, port)
	reqBuf = append(reqBuf, portBuf...)

	_, err := writer.Write(reqBuf)
	return err
}

// Transfer is a high performance bidirectional transfer using io.CopyBuffer
func Transfer(dest io.WriteCloser, src io.ReadCloser) {
	defer dest.Close()
	defer src.Close()
	buf := make([]byte, 32*1024) // 32KB buffer
	io.CopyBuffer(dest, src, buf)
}
