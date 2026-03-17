# Use a multi-stage build for Go
FROM golang:1.23-alpine AS builder

WORKDIR /app
COPY go.mod go.sum ./
RUN go mod download

COPY common /app/common
COPY server /app/server
COPY client /app/client

# Build the server and client statically
RUN CGO_ENABLED=0 GOOS=linux go build -o /app/bin/macproxy-server /app/server
RUN CGO_ENABLED=0 GOOS=linux go build -o /app/bin/macproxy-client /app/client

# Final image using existing base to avoid pull timeouts
FROM golang:1.23-alpine

WORKDIR /app
COPY --from=builder /app/bin/macproxy-server /app/macproxy-server
COPY --from=builder /app/bin/macproxy-client /app/macproxy-client

# A simple script to decide which binary to run based on args
RUN echo -e '#!/bin/sh\nif [ "$1" = "server" ]; then\n  exec /app/macproxy-server\nelse\n  exec /app/macproxy-client\nfi' > /app/entrypoint.sh && chmod +x /app/entrypoint.sh

ENTRYPOINT ["/app/entrypoint.sh"]
