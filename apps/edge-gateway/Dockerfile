FROM golang:1.27-alpine AS builder
WORKDIR /src
COPY go.mod main.go ./
RUN CGO_ENABLED=0 GOOS=linux go build -o /out/edge-gateway .

FROM gcr.io/distroless/static-debian12:nonroot
EXPOSE 8080
COPY --from=builder /out/edge-gateway /edge-gateway
USER 65532:65532
ENTRYPOINT ["/edge-gateway"]
