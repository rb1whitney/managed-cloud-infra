IMAGE ?= localhost:5000/audit-service:local

.PHONY: test image push
test:
	python3 -m unittest discover -s tests -v

image:
	podman build -t $(IMAGE) .

push:
	podman push --tls-verify=false $(IMAGE)
