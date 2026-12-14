extends RefCounted
## Native text-only bot chat conversion. Tables come from the installed Jsoup,
## exported offline; the Java reference is never loaded by the server.
const Text = preload("res://room_text.gd")
const DATA_PATH := "res://data/bot-html-text.json"
var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
static func letter(cp: int) -> bool:
	return cp >= 65 and cp <= 90 or cp >= 97 and cp <= 122
static func digit(cp: int) -> bool:
	return cp >= 48 and cp <= 57
static func white(value: String) -> bool:
	return value.ends_with(" ")
static func normalized(value: String, strip_leading: bool) -> String:
	var result := ""; var last_white := false; var reached := false
	for character in value:
		var cp := character.unicode_at(0)
		if cp in [32,9,10,12,13,160]:
			if strip_leading and not reached or last_white: continue
			result += " "; last_white = true
		elif cp not in [8203,173]: result += character; last_white = false; reached = true
	return result
func tag_info(tag: String) -> Dictionary:
	return data.tags.get(tag,{"block":false,"empty":false,"preserve":false})
func parse_native(value: String) -> Dictionary:
	var builder = ClassDB.instantiate("HittyHtmlTree")
	if builder == null:return {"error":"bot_chat_html_parser_unavailable"}
	var tree: Dictionary = builder.parse(protect_entities(value))
	if tree.has("error"):return tree
	return {"value":Text.java_trim(render(tree.nodes,0,""))}
func protect_entities(value: String) -> String:
	# Protect text tokens only. Quoted attributes, comments and raw-text
	# elements may contain apparent tags/entities that are not markup.
	var result := "";var cursor := 0;var lower := value.to_lower()
	while cursor < value.length():
		var start := value.find("<",cursor)
		if start < 0:result += protect_names(value.substr(cursor));break
		result += protect_names(value.substr(cursor,start-cursor))
		if value.substr(start,4) == "<!--":
			var end := value.find("-->",start+4);end = value.length() if end < 0 else end+3
			result += value.substr(start,end-start);cursor = end;continue
		var name_at := start+(2 if value.substr(start,2) == "</" else 1);var closing := name_at == start+2
		if name_at >= value.length() or not letter(value.unicode_at(name_at)):
			if name_at < value.length() and value[name_at] in ["!","?"]:
				var end := value.find(">",name_at);end = value.length() if end < 0 else end+1
				result += value.substr(start,end-start);cursor = end;continue
			result += "<";cursor = start+1;continue
		var name_end := name_at
		while name_end < value.length() and value[name_end] not in [" ","\t","\n","\r","\f","/",">"]:name_end += 1
		var tag := value.substr(name_at,name_end-name_at).to_lower();var end := name_end;var quote := ""
		while end < value.length():
			if not quote.is_empty():
				if value[end] == quote:quote = ""
			elif value[end] in ["'",'"']:quote = value[end]
			elif value[end] == ">":break
			end += 1
		if end >= value.length():result += value.substr(start);break
		result += value.substr(start,end+1-start);cursor = end+1
		if closing or tag not in ["script","style","xmp","iframe","noembed","noframes","plaintext","textarea","title"]:continue
		var close := lower.find("</"+tag,cursor) if tag != "plaintext" else -1
		while close >= 0:
			var after := close+tag.length()+2
			if after < value.length() and value[after] in [" ","\t","\n","\r","\f","/",">"]:break
			close = lower.find("</"+tag,after)
		var content := value.substr(cursor,(value.length() if close < 0 else close)-cursor)
		result += protect_names(content) if tag in ["textarea","title"] else content
		if close < 0:break
		cursor = close
	return result
func protect_names(value: String) -> String:
	# The installed Jsoup consumes an entire named entity candidate before
	# checking its table. HTML5 otherwise accepts a shorter legacy prefix.
	var result := "";var cursor := 0
	while cursor < value.length():
		if value[cursor] != "&":result += value[cursor];cursor += 1;continue
		var first := cursor+1;var end := first
		while end < value.length() and letter(value.unicode_at(end)):end += 1
		while end < value.length() and digit(value.unicode_at(end)):end += 1
		var name := value.substr(first,end-first);var semicolon := end < value.length() and value[end] == ";"
		result += "&amp;" if not name.is_empty() and (not data.entities.has(name) or not semicolon and name not in data.base) else "&"
		cursor += 1
	return result
func parse(value: String) -> Dictionary:
	return parse_native(value)
func render(nodes: Array, index: int, accumulated: String) -> String:
	# Explicit traversal also handles deeply nested user markup without a
	# GDScript call-stack overflow. -1 is the original block-tail separator.
	var pending: Array = [index]
	while not pending.is_empty():
		var current := int(pending.pop_back())
		if current == -1:
			if not white(accumulated):accumulated += " "
			continue
		var node: Dictionary = nodes[current];var tag := str(node.tag)
		if tag == "#text":
			var preserve := false;var parent := int(node.parent)
			for _depth in 6:
				if parent < 0:break
				if tag_info(str(nodes[parent].tag)).preserve:preserve = true;break
				parent = int(nodes[parent].parent)
			accumulated += str(node.value) if preserve else normalized(str(node.value),white(accumulated));continue
		if not accumulated.is_empty() and (tag_info(tag).block or tag == "br") and not white(accumulated):accumulated += " "
		var children: Array = node.children
		for offset in range(children.size()-1,-1,-1):
			var child := int(children[offset])
			if tag_info(str(nodes[child].tag)).block and offset+1 < children.size() and str(nodes[children[offset+1]].tag) == "#text":pending.append(-1)
			pending.append(child)
	return accumulated
func stable(value: String) -> Dictionary:
	var filtered := parse(value); var count := 0
	if filtered.has("error"): return filtered
	while str(filtered.value).nocasecmp_to(value) != 0:
		if count >= 5: return {"clear":true}
		value = str(filtered.value); filtered = parse(value); count += 1
		if filtered.has("error"): return filtered
	return {"value":value}
