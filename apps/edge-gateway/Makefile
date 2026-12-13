IMAGE ?= localhost:5000/edge-gateway:local

.PHONY: test build image push
test:
	go test -v ./...

build:
	CGO_ENABLED=0 go build -o bin/edge-gateway .

image:
	podman build -t $(IMAGE) .

push:
	podman push --tls-verify=false $(IMAGE)
