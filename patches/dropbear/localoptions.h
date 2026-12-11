/* Skyworth GN630V stock firmware (EN7523 / AN7529, Linux 4.4, 32-bit ARM userland). */
#define DROPBEAR_SVR_AGENTFWD 0
#define DROPBEAR_SVR_REMOTETCPFWD 0
#define DROPBEAR_SVR_LOCALSTREAMFWD 0
#define DROPBEAR_SVR_REMOTESTREAMFWD 0
#define DROPBEAR_SFTPSERVER 0
#define DROPBEAR_SK_KEYS 0
#define DROPBEAR_SNTRUP761 0       /* keep curve25519 + mlkem768 hybrid */
#define DROPBEAR_DSS 0
#define DSS_PRIV_FILENAME "/usr/ubifs/dropbear/dropbear_dss_host_key"
#define RSA_PRIV_FILENAME "/usr/ubifs/dropbear/dropbear_rsa_host_key"
#define ECDSA_PRIV_FILENAME "/usr/ubifs/dropbear/dropbear_ecdsa_host_key"
#define ED25519_PRIV_FILENAME "/usr/ubifs/dropbear/dropbear_ed25519_host_key"
#define DROPBEAR_PIDFILE "/tmp/dropbear.pid"
#define DEFAULT_PATH "/bin:/sbin:/usr/bin:/usr/sbin:/userfs/bin"
#define DEFAULT_ROOT_PATH "/bin:/sbin:/usr/bin:/usr/sbin:/userfs/bin"
