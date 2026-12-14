extends RefCounted
## Original FurnitureVoteCounterLogic timing, independent of sprite animations.
var total := 0.0
var current := 0.0
var last_update := 0.0
var interval := 33.0
func update_total(value: float, now: float) -> void:
	total = value
	if last_update == 0:
		current = value; last_update = now; return
	if total != current:
		interval = minf(33.0,1000.0/absf(total-current)); last_update = now
func active() -> bool: return current != total
func step(now: float) -> bool:
	if current == total or now < last_update+interval: return false
	var delta := now-last_update
	var direction := -1.0 if total < current else 1.0
	var count := minf(delta/interval,direction*(total-current))
	current += direction*count
	last_update = now-(delta-count*interval)
	return true
