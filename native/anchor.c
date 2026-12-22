/* anchors the native part so c_libs links */ int jc_native_anchor = 1;

/* OAuth storage. Keep credentials out of argv, the environment and config files.
   The slice ABI matches Goose's sl_u8. Load Security only for Keychain operations. */
#include <stdint.h>
#include <string.h>
#ifdef __APPLE__
#include <dlfcn.h>
#include <Security/Security.h>
#endif
typedef struct { uint8_t *data; int64_t len; } jc_slice;
// op 0 read, 1 upsert, 2 delete. Missing = 0, unavailable/error = -1.
int32_t jc_oauth_store(int32_t op, jc_slice account, jc_slice value) {
#ifdef __APPLE__
    static const char service[] = "jgoose.oauth.v1";
    static void *lib;
    if (!lib) lib = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LOCAL | RTLD_LAZY);
    if (!lib || account.len <= 0 || account.len > 4096 || value.len > 32768) return -1;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#define LOAD(name) __typeof__(&name) fn_##name = dlsym(lib, #name); if (!fn_##name) return -1
    LOAD(SecKeychainFindGenericPassword);
    LOAD(SecKeychainAddGenericPassword);
    LOAD(SecKeychainItemModifyAttributesAndData);
    LOAD(SecKeychainItemDelete);
    LOAD(SecKeychainItemFreeContent);
    LOAD(CFRelease);
#undef LOAD
    SecKeychainItemRef item = NULL;
    UInt32 n = 0;
    void *bytes = NULL;
    OSStatus rc = fn_SecKeychainFindGenericPassword(NULL, sizeof service-1, service,
        account.len, (const char *)account.data, op == 0 ? &n : NULL, op == 0 ? &bytes : NULL, &item);
    if (rc == errSecItemNotFound) {
        if (op != 1) return 0;
        return fn_SecKeychainAddGenericPassword(NULL, sizeof service-1, service, account.len,
            (const char *)account.data, value.len, value.data, NULL) == 0 ? 1 : -1;
    }
    if (rc != 0) return -1;
    if (op == 0) {
        if (n && n <= value.len) memcpy(value.data, bytes, n);
        else rc = errSecParam;
        fn_SecKeychainItemFreeContent(NULL, bytes);
    } else if (op == 1) rc = fn_SecKeychainItemModifyAttributesAndData(item, NULL, value.len, value.data);
    else if (op == 2) rc = fn_SecKeychainItemDelete(item);
    else rc = errSecParam;
    fn_CFRelease(item);
    return rc ? -1 : (op == 0 ? (int32_t)n : 1);
#pragma clang diagnostic pop
#else
    (void)op; (void)account; (void)value;
    return -1;
#endif
}
