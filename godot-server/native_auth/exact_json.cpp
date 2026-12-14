#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <charconv>
#include <cmath>
#include <string>
using namespace godot;

// Validate syntax/Unicode with Godot, then reconstruct numbers using the C++17
// correctly rounded decimal conversion. Godot's decimal parser loses the last
// significant digit in e.g. 101.69999999999999, changing simulation boundaries.
class HittyExactJson : public RefCounted {
    GDCLASS(HittyExactJson, RefCounted);
    struct Reader {
        std::string text; size_t at = 0; bool ok = true;
        void space() { while (at < text.size() && (text[at]==' ' || text[at]=='\t' || text[at]=='\r' || text[at]=='\n')) ++at; }
        bool take(char c) { space(); if (at < text.size() && text[at]==c) { ++at; return true; } return false; }
        String string() {
            space(); const size_t begin=at++;
            while (at < text.size()) { const char c=text[at++]; if (c=='\\') { ++at; continue; } if(c=='"') return JSON::parse_string(String::utf8(text.data()+begin,at-begin)); }
            ok=false; return String();
        }
        Variant value(int depth=0) {
            space(); if (at>=text.size() || depth>512) { ok=false; return Variant(); }
            const char c=text[at];
            if(c=='"') return string();
            if(c=='{') {
                ++at; Dictionary object; if(take('}')) return object;
                do { space(); if(at>=text.size() || text[at]!='"') {ok=false;return Variant();} String key=string(); if(!take(':')) {ok=false;return Variant();} object[key]=value(depth+1); if(!ok)return Variant(); if(take('}'))return object; } while(take(','));
                ok=false;return Variant();
            }
            if(c=='[') {
                ++at; Array array; if(take(']'))return array;
                do {array.push_back(value(depth+1));if(!ok)return Variant();if(take(']'))return array;} while(take(','));
                ok=false;return Variant();
            }
            for (const auto *literal : {"true","false","null"}) {
                const size_t count=std::char_traits<char>::length(literal);
                if(text.compare(at,count,literal)==0) {at+=count;if(c=='t')return true;if(c=='f')return false;return Variant();}
            }
            const size_t begin=at;
            if(text[at]=='-')++at;
            const auto digit=[&]() {return at<text.size() && text[at]>='0' && text[at]<='9';};
            if(!digit()) {ok=false;return Variant();}
            if(text[at]=='0') {++at;if(digit()) {ok=false;return Variant();}}
            else while(digit())++at;
            if(at<text.size() && text[at]=='.') {++at;if(!digit()) {ok=false;return Variant();}while(digit())++at;}
            if(at<text.size() && (text[at]=='e'||text[at]=='E')) {++at;if(at<text.size() && (text[at]=='+'||text[at]=='-'))++at;if(!digit()) {ok=false;return Variant();}while(digit())++at;}
            double number=0;auto result=std::from_chars(text.data()+begin,text.data()+at,number,std::chars_format::general);
            if(begin==at || result.ec!=std::errc() || result.ptr!=text.data()+at || !std::isfinite(number)) {ok=false;return Variant();}
            return number; // Godot JSON numeric representation remains float64.
        }
    };
protected:
    static void _bind_methods() {ClassDB::bind_method(D_METHOD("parse", "text"), &HittyExactJson::parse);}
public:
    Dictionary parse(const String &text) const {
        Dictionary result; result["ok"]=false;
        const auto bytes=text.utf8();Reader reader{std::string(bytes.get_data(),bytes.length())};
        const Variant data=reader.value();reader.space();
        if(reader.ok && reader.at==reader.text.size()) {
            Ref<JSON> validator;validator.instantiate();if(validator->parse(text)!=OK)return result;
            result["ok"]=true;result["data"]=data;
        }
        return result;
    }
};
void register_exact_json() {ClassDB::register_class<HittyExactJson>();}
