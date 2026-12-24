FROM scratch
COPY ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --chmod=0555 island-relay /relay
USER 65532:65532
ENTRYPOINT ["/relay"]
