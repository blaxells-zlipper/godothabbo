extends RefCounted
## One SQL owner, bounded fairness between player requests and maintenance.
## Ready background jobs rotate; a permanently due job cannot monopolize it.
var next_background := 0
var prefer_request := true
func select(ready: Array, request_pending: bool) -> int:
	if request_pending and prefer_request:
		prefer_request = false
		return -1
	for offset in ready.size():
		var index := (next_background+offset)%ready.size()
		if not ready[index]:continue
		next_background = (index+1)%ready.size()
		prefer_request = true
		return index
	if request_pending:
		prefer_request = false
		return -1
	return -2
