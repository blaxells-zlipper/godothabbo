extends RefCounted
## InteractionVoteCounter's CSV state and Java int arithmetic.
static func parse(text: String) -> Dictionary:
	if not text.contains(","): text = "1,0"
	var bits := text.split(",",true)
	while not bits.is_empty() and bits[-1].is_empty(): bits.remove_at(bits.size()-1)
	if bits.size() < 2: return {"error":"invalid_vote_counter_state"}
	var number := str(bits[1])
	if number != number.strip_edges() or not number.is_valid_int() or int(number) < -2147483648 or int(number) > 2147483647: return {"error":"invalid_vote_counter_state"}
	return {"raw":text,"frozen":bits[0] == "1","votes":int(number),"voters":{}}
static func encode(state: Dictionary) -> String: return ("1" if state.frozen else "0")+","+str(state.votes)
static func vote(state: Dictionary, uid: int, value: int) -> Dictionary:
	var next: Dictionary = state.duplicate(true)
	if state.frozen or state.voters.has(uid): return next
	next.voters[uid] = true
	var score := (int(state.votes)+value)&0xffffffff
	if score >= 2147483648: score -= 4294967296
	next.votes = score; next.raw = encode(next)
	return next
static func toggle(state: Dictionary) -> Dictionary:
	var next: Dictionary = state.duplicate(true); next.frozen = not state.frozen
	if not next.frozen: next.votes = 0; next.voters.clear()
	next.raw = encode(next)
	return next
static func object_data(state: Dictionary) -> Dictionary:
	return {"type":3,"state":"0" if state.frozen else "1","result":int(state.votes)}
