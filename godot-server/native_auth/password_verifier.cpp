#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <array>
#include <cstdint>
extern "C" {
#include "crypt_blowfish.h"
}
using namespace godot;
void register_exact_json();
void register_html_tree();

class HittyPasswordVerifier : public RefCounted {
    GDCLASS(HittyPasswordVerifier, RefCounted);
    static void wipe(char *data, size_t size) {
        volatile char *p = data;
        while (size--) *p++ = 0;
    }
protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("verify_bcrypt", "password", "encoded", "max_cost"), &HittyPasswordVerifier::verify_bcrypt, DEFVAL(16));
        ClassDB::bind_method(D_METHOD("hash_bcrypt", "password", "entropy", "cost"), &HittyPasswordVerifier::hash_bcrypt, DEFVAL(10));
    }
public:
    String hash_bcrypt(const PackedByteArray &password, const PackedByteArray &entropy, int64_t cost) const {
        if (entropy.size() != 16 || password.is_empty() || cost < 4 || cost > 16) return String();
        for (int64_t i=0; i<password.size(); ++i) if (password[i] == 0) return String();
        std::array<char,73> key{};
        for (int64_t i=0; i<password.size() && i<72; ++i) key[i] = static_cast<char>(password[i]);
        std::array<char,32> salt{};
        std::array<char,64> output{};
        char *setting = _crypt_gensalt_blowfish_rn("$2y$", static_cast<unsigned long>(cost),
            reinterpret_cast<const char *>(entropy.ptr()), static_cast<int>(entropy.size()), salt.data(), static_cast<int>(salt.size()));
        char *result = setting ? _crypt_blowfish_rn(key.data(), setting, output.data(), static_cast<int>(output.size())) : nullptr;
        String encoded = result ? String::utf8(output.data()) : String();
        wipe(key.data(), key.size()); wipe(salt.data(), salt.size()); wipe(output.data(), output.size());
        return encoded;
    }
    // 1 match, 0 mismatch/invalid encoding, -1 unsupported algorithm/cost.
    // Pure reentrant code: callers can use a Godot worker, with no scene access.
    int64_t verify_bcrypt(const PackedByteArray &password, const String &encoded, int64_t max_cost) const {
        const auto setting = encoded.utf8();
        if (setting.length() != 60) return 0;
        const char *hash = setting.get_data();
        if (hash[0] != '$' || hash[1] != '2' || hash[3] != '$' || hash[6] != '$') return -1;
        if (hash[2] != 'a' && hash[2] != 'b' && hash[2] != 'x' && hash[2] != 'y') return -1;
        if (hash[4] < '0' || hash[4] > '9' || hash[5] < '0' || hash[5] > '9') return 0;
        const int cost = (hash[4]-'0')*10 + hash[5]-'0';
        if (cost < 4 || cost > 31) return 0;
        if (cost > max_cost) return -1;
        std::array<char,73> key{};
        for (int64_t i=0; i<password.size() && i<72; ++i) key[i] = static_cast<char>(password[i]);
        std::array<char,64> output{};
        char *result = _crypt_blowfish_rn(key.data(), hash, output.data(), static_cast<int>(output.size()));
        unsigned int difference = result ? 0u : 1u;
        for (int i=0; i<60; ++i) difference |= static_cast<unsigned char>(output[i]) ^ static_cast<unsigned char>(hash[i]);
        wipe(key.data(), key.size());
        wipe(output.data(), output.size());
        return difference == 0 ? 1 : 0;
    }
};

static void initialize_auth(ModuleInitializationLevel level) {
    if (level == MODULE_INITIALIZATION_LEVEL_SCENE) { ClassDB::register_class<HittyPasswordVerifier>(); register_exact_json(); register_html_tree(); }
}
static void terminate_auth(ModuleInitializationLevel) {}
extern "C" GDExtensionBool GDE_EXPORT hitty_auth_init(GDExtensionInterfaceGetProcAddress proc, GDExtensionClassLibraryPtr library, GDExtensionInitialization *init) {
    GDExtensionBinding::InitObject object(proc, library, init);
    object.register_initializer(initialize_auth);
    object.register_terminator(terminate_auth);
    object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
    return object.init();
}
