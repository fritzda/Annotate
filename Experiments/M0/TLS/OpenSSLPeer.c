#include <arpa/inet.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

static int fail(const char *step) {
    fprintf(stderr, "FAIL OpenSSL peer: %s\n", step);
    return EXIT_FAILURE;
}

static int matches_pin(X509 *expected, X509 *peer) {
    unsigned char expected_pin[32], actual_pin[32];
    unsigned int expected_size = 0, actual_size = 0;
    return peer &&
        X509_digest(expected, EVP_sha256(), expected_pin, &expected_size) == 1 &&
        X509_digest(peer, EVP_sha256(), actual_pin, &actual_size) == 1 &&
        expected_size == sizeof(expected_pin) && actual_size == sizeof(actual_pin) &&
        CRYPTO_memcmp(expected_pin, actual_pin, sizeof(expected_pin)) == 0;
}

// Receives a throwaway public certificate on stdin. The sole peer address is 127.0.0.1.
int main(int argc, char **argv) {
    alarm(5);
    if (argc != 2) return fail("expected a loopback port");
    char *end = NULL;
    long port = strtol(argv[1], &end, 10);
    if (end == argv[1] || *end || port < 1 || port > 65535) return fail("invalid port");

    X509 *pinned = d2i_X509_fp(stdin, NULL);
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    if (!pinned || !ctx ||
        SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION) != 1 ||
        SSL_CTX_set_max_proto_version(ctx, TLS1_3_VERSION) != 1 ||
        X509_STORE_add_cert(SSL_CTX_get_cert_store(ctx), pinned) != 1) return fail("setup");
    SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
    SSL_CTX_set_options(ctx, SSL_OP_NO_TICKET);
    SSL_CTX_set_session_cache_mode(ctx, SSL_SESS_CACHE_OFF);

    struct sockaddr_in endpoint = {
        .sin_family = AF_INET, .sin_port = htons((uint16_t)port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)
    };
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0 || connect(fd, (struct sockaddr *)&endpoint, sizeof(endpoint)) != 0)
        return fail("loopback connection");
    SSL *tls = SSL_new(ctx);
    if (!tls || SSL_set_fd(tls, fd) != 1 ||
        SSL_set_tlsext_host_name(tls, "localhost") != 1 || SSL_set1_host(tls, "localhost") != 1 ||
        SSL_connect(tls) != 1 || SSL_version(tls) != TLS1_3_VERSION ||
        SSL_get_verify_result(tls) != X509_V_OK || !matches_pin(pinned, SSL_get0_peer_certificate(tls)))
        return fail("pinned TLS 1.3 handshake");

    static const char label[] = "EXPORTER-Channel-Binding";
    const unsigned char unused_context_byte = 0;
    unsigned char binding[32], digest[32], apple_digest[32];
    unsigned int digest_size = 0;
    if (SSL_export_keying_material(tls, binding, sizeof(binding), label, sizeof(label) - 1,
                                   &unused_context_byte, 0, 1) != 1 ||
        EVP_Digest(binding, sizeof(binding), digest, &digest_size, EVP_sha256(), NULL) != 1 ||
        digest_size != sizeof(digest)) return fail("explicit empty-context exporter");
    OPENSSL_cleanse(binding, sizeof(binding));

    size_t received = 0;
    while (received < sizeof(apple_digest)) {
        size_t count = 0;
        if (SSL_read_ex(tls, apple_digest + received, sizeof(apple_digest) - received, &count) != 1 || count == 0)
            return fail("reference digest transfer");
        received += count;
    }
    if (CRYPTO_memcmp(digest, apple_digest, sizeof(digest)) != 0) return fail("exporters disagree");
    SSL_shutdown(tls);
    SSL_free(tls);
    SSL_CTX_free(ctx);
    X509_free(pinned);
    close(fd);
    return EXIT_SUCCESS;
}
