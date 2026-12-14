extends RefCounted
## Installed Room/RoomUnit thresholds and exact signed-Java-counter semantics.
const IDLE_CYCLES := 240
const KICK_CYCLES := 480
static func boolean(value: String) -> bool: return value in ["1","true"]
static func idle(timer: int) -> bool: return timer > IDLE_CYCLES
static func advance(timer: int, dance: int, enabled: bool, owner: bool, cancelled := false) -> Dictionary:
	var next := timer
	var idled := false; var kick := false
	if enabled:
		next = (timer+1)&0xffffffff
		if next >= 2147483648: next -= 4294967296
		if not idle(timer): idled = idle(next) and dance == 0
		else: kick = not owner and next >= KICK_CYCLES and not cancelled
	return {"timer":next,"idle":idle(next),"idled":idled,"kick":kick}
