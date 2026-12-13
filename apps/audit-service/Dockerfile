FROM python:3.12-alpine

# Pick up fixes released after the base image was published
RUN apk upgrade --no-cache
WORKDIR /app
RUN addgroup -S app && adduser -S -G app app
COPY audit_service ./audit_service
USER app
EXPOSE 8000
ENTRYPOINT ["python3", "-m", "audit_service.server"]
