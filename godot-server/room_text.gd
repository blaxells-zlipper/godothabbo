extends RefCounted
## Installed WordFilter semantics, including its literal '(?i)' replacement.
var folding: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/room-text-folding.json"))
var words: Array = []
var normalise := true

static func java_length(text: String) -> int:
	return text.to_utf16_buffer().size()/2

static func java_trim(text: String) -> String:
	var first := 0; var last := text.length()
	while first < last and text.unicode_at(first) <= 32: first += 1
	while last > first and text.unicode_at(last-1) <= 32: last -= 1
	return text.substr(first,last-first)

static func java_cut(text: String, maximum: int) -> String:
	var result := ""; var units := 0
	for character in text:
		var size := 2 if character.unicode_at(0) > 65535 else 1
		if units+size > maximum:
			if units < maximum: result += "?" # Java UTF-8 encoder's split-surrogate replacement.
			break
		result += character; units += size
	return result

func normalized(text: String) -> String:
	var folded := ""
	for character in text:
		var cp := character.unicode_at(0)
		folded += character if cp < 128 else str(folding.get(str(cp),""))
	for character in [",",".",";",":","'","\""]: folded = folded.replace(character," ")
	folded = folded.replace("I","l").replace("1","i").replace("|","i").replace("2","z").replace("3","e").replace("4","a").replace("5","s").replace("8","b").replace("0","o").replace("$","s")
	folded = java_trim(folded)
	var result := ""; var modifier := false
	for character in folded:
		if character in ["^","`"]:
			if not modifier: result += " "
			modifier = true
		else: modifier = false; result += character
	return result

func filter(text: String) -> String:
	var filtered := normalized(text) if normalise else text
	var found := false
	for word in words:
		if filtered.to_lower().contains(str(word.key).to_lower()):
			filtered = filtered.replace("(?i)"+str(word.key),str(word.replacement)); found = true
	return filtered if found else text
