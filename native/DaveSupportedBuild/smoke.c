#include <dave/dave.h>
#include <openssl/crypto.h>
#include <stdio.h>
#include <string.h>

static void discard_log(DAVELoggingSeverity severity, const char *file, int line, const char *message) {
    (void)severity; (void)file; (void)line; (void)message;
}

int main(void) {
    daveSetLogSinkCallback(discard_log);
    const char *version = OpenSSL_version(OPENSSL_VERSION);
    if (strncmp(version, "OpenSSL 3.5.9 ", 14) != 0) return 1;
    DAVESessionHandle session = daveSessionCreate(NULL, NULL, NULL, NULL);
    if (!session) return 2;
    uint16_t protocol = daveMaxSupportedProtocolVersion();
    if (!protocol) return 3;
    daveSessionInit(session, protocol, 123, "456");
    uint8_t *package = NULL;
    size_t length = 0;
    daveSessionGetMarshalledKeyPackage(session, &package, &length);
    if (!package || !length) return 4;
    daveFree(package);
    daveSessionDestroy(session);
    printf("%s; DAVE protocol %u; key package generated (%zu bytes)\n", version, protocol, length);
    return 0;
}
