#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <lexbor/html/html.h>
#include <lexbor/dom/interfaces/element.h>
#include <lexbor/dom/interfaces/text.h>
#include <lexbor/html/interfaces/template_element.h>
#include <vector>
using namespace godot;

class HittyHtmlTree : public RefCounted {
    GDCLASS(HittyHtmlTree, RefCounted);
protected:
    static void _bind_methods() {ClassDB::bind_method(D_METHOD("parse", "html"), &HittyHtmlTree::parse);}
public:
    Dictionary parse(const String &html) const {
        Dictionary result;
        const auto bytes=html.utf8();
        lxb_html_document_t *document=lxb_html_document_create();
        if(!document) {result["error"]="bot_chat_html_allocation_failed";return result;}
        const auto status=lxb_html_document_parse(document,reinterpret_cast<const lxb_char_t *>(bytes.get_data()),bytes.length());
        if(status!=LXB_STATUS_OK) {lxb_html_document_destroy(document);result["error"]="bot_chat_html_parse_failed";return result;}
        Array nodes;
        struct Entry {lxb_dom_node_t *node;int64_t parent;};
        std::vector<Entry> stack{{lxb_dom_interface_node(document),-1}};
        while(!stack.empty()) {
            const auto entry=stack.back();stack.pop_back();auto *node=entry.node;
            Dictionary value;Array children;String tag="#comment";
            if(node->type==LXB_DOM_NODE_TYPE_DOCUMENT)tag="#root";
            else if(node->type==LXB_DOM_NODE_TYPE_ELEMENT) {
                size_t count=0;const auto *name=lxb_dom_element_local_name(lxb_dom_interface_element(node),&count);
                tag=String::utf8(reinterpret_cast<const char *>(name),count).to_lower();
            } else if(node->type==LXB_DOM_NODE_TYPE_TEXT) {
                tag="#text";const auto data=lxb_dom_interface_text(node)->char_data.data;
                value["value"]=String::utf8(reinterpret_cast<const char *>(data.data),data.length);
            }
            value["tag"]=tag;value["parent"]=entry.parent;value["children"]=children;
            const int64_t index=nodes.size();nodes.push_back(value);
            if(entry.parent>=0) {Dictionary parent=nodes[entry.parent];Array siblings=parent["children"];siblings.push_back(index);}
            if(tag!="script" && tag!="style")for(auto *child=node->last_child;child;child=child->prev)stack.push_back({child,index});
            if(node->type==LXB_DOM_NODE_TYPE_ELEMENT && node->ns==LXB_NS_HTML && node->local_name==LXB_TAG_TEMPLATE) {
                auto *content=reinterpret_cast<lxb_html_template_element_t *>(node)->content;
                if(content)for(auto *child=lxb_dom_interface_node(content)->last_child;child;child=child->prev)stack.push_back({child,index});
            }
        }
        lxb_html_document_destroy(document);result["nodes"]=nodes;return result;
    }
};
void register_html_tree() {ClassDB::register_class<HittyHtmlTree>();}
