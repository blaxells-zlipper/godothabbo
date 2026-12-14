extends RefCounted
const Text = preload("res://room_text.gd")

static func emotion(text: String) -> int:
	for pair in [[1,[":)",":-)",":]"]],[2,[":@",">:("]],[3,[":o",":O",":0","O.o","o.O","O.O"]],[4,[":(",":-(",":["]]]:
		for token in pair[1]:
			if text.contains(token): return int(pair[0])
	return 0

static func trim_end(text: String) -> String:
	var length := text.length()
	while length > 0 and text.unicode_at(length-1) in [9,10,11,12,13,32]: length -= 1
	return text.substr(0,length) if length > 0 else " "

static func ascii_lower(text: String) -> String:
	var result := ""
	for character in text:
		var cp := character.unicode_at(0)
		result += String.chr(cp+32) if cp >= 65 and cp <= 90 else character
	return result

static func room_filter(text: String, words: Array) -> String:
	# Java (?i) without UNICODE_CASE folds ASCII only; Pattern.quote is literal.
	for word in words:
		var key := ascii_lower(str(word))
		if key.is_empty(): continue
		var folded := ascii_lower(text); var result := ""; var cursor := 0
		while true:
			var at := folded.find(key,cursor)
			if at < 0: result += text.substr(cursor); break
			result += text.substr(cursor,at-cursor)+"bobba"; cursor = at+key.length()
		text = result
	return text

static func filtered(text: String, words: Array, normalise: bool, club: bool, bypass: bool) -> Dictionary:
	if not club:
		for token in ["@red@","@cyan@","@blue@","@green@","@purple@"]: text = text.replace(token,"")
	if bypass: return {"text":text,"hidden":false}
	var filter := Text.new()
	var normalized := filter.normalized(text).to_lower()
	for word in words:
		if int(word.get("report",0)) == 1 and normalized.contains(str(word.key)): return {"error":"moderation_report_pending"}
	for word in words:
		if int(word.get("hide",0)) == 1 and normalized.contains(str(word.key)): return {"text":"","hidden":true}
	var lower := filter.normalized(text.to_lower()) if normalise else text.to_lower()
	var found := false
	for word in words:
		if lower.to_lower().contains(str(word.key).to_lower()):
			lower = lower.replace(str(word.key),str(word.replacement)); found = true
	return {"text":lower if found else text,"hidden":false}

static func recipients(sender: Dictionary, people: Array, kind: String, target: int, distance: int, tent: Variant = null, whisper_group: Array = []) -> Dictionary:
	var normal: Array = []; var staff: Array = []; var tent_staff: Array = []
	for person in people:
		var id := int(person.id)
		if kind == "whisper":
			if id == int(sender.id) or id == target or whisper_group.has(id):
				if not person.ignored: normal.append(id)
			elif person.see_whispers: staff.append(id)
		else:
			var inside: bool = tent == null or tent.has_point(Vector2i(int(person.x),int(person.y)))
			if not person.ignored and inside and (kind == "shout" or id == int(sender.id) or person.rights or sender.no_limit or Vector2(sender.x,sender.y).distance_to(Vector2(person.x,person.y)) <= distance): normal.append(id)
			elif not inside and person.get("see_tent",false): tent_staff.append(id)
	return {"normal":normal,"staff":staff,"tent_staff":tent_staff}

static func flood_duration(base: int, times: int) -> int:
	return base+base*times*times
