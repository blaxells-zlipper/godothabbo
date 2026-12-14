extends RefCounted
## Presentation only. Landing, score and valid controls remain server-owned.
static func lido_step(d: Dictionary, at: float, held = null) -> Dictionary:
	if d.phase == "lift":
		if at-d.phaseAt >= 1.5: d.phase = "run"; d.phaseAt = at
		return d
	if d.phase == "run":
		var running: bool = bool(held) if held != null else at <= d.get("runUntil",0)
		d.speed = minf(3.2,d.speed+.5) if running else maxf(0,d.speed-.5)
		d.x -= 2*d.speed; d.y += d.speed; d.action = "run" if d.speed > .01 else "std"
		if d.x <= 396: d.phase = "air"; d.velocity = 1; d.phaseAt = at; d.action = "jmp"
		if at-d.phaseAt > 15: d.phase = "air"; d.x = 393; d.y = 175; d.velocity = 1; d.phaseAt = at; d.action = "jmp"
	elif d.phase == "air":
		d.x -= 2*d.speed; d.y += d.speed-d.velocity; d.velocity = maxf(-12,d.velocity-1.5); d.speed = maxf(0,d.speed-.08)
		if d.view == "tower" and d.x > 393 and d.y >= 99+(545-d.x)/2: d.y = 99+(545-d.x)/2; d.phase = "run"; d.action = "std"; d.velocity = 0
		if d.view == "tower" and d.y > 511: d.view = "diving"; d.y = -20
		if d.view == "diving" and d.y >= 310+(429-d.x)/2: d.y = 310+(429-d.x)/2; d.phase = "splash"; d.phaseAt = at
	return d

static func lido_dive(model: Dictionary, stamp: float, now: float, held = null) -> Dictionary:
	var d := model.duplicate(true)
	var elapsed := clampf(now-stamp,0,1.25)
	var steps := floori(elapsed/.1+.00001)
	for step in range(1,steps+1): lido_step(d,stamp+step*.1,held)
	var next := lido_step(d.duplicate(true),stamp+(steps+1)*.1,held)
	if next.phase == d.phase and next.view == d.view:
		var t := (elapsed-steps*.1)/.1
		d.x = lerpf(d.x,next.x,t); d.y = lerpf(d.y,next.y,t)
	# Wait for the authoritative swimmer tile before drawing the splash there.
	if d.phase == "splash" and model.phase != "splash": d.phase = "air"
	return d

static func lido_position(player: Dictionary, now: float) -> Dictionary:
	var path: Array = player.get("path",[])
	var elapsed := maxf(0,now-player.get("stepAt",now))
	var steps := mini(path.size(),floori(elapsed/.3))
	var from := Vector2(path[steps-1][0],path[steps-1][1]) if steps > 0 else Vector2(player.x,player.y)
	var next := Vector2(path[steps][0],path[steps][1]) if steps < path.size() else from
	var t := clampf((elapsed-steps*.3)/.3,0,1)
	var dir := int(player.get("direction",2))
	if next != from: dir = posmod(roundi(atan2(next.y-from.y,next.x-from.x)/(PI/4))+10,8)
	return {"position":from.lerp(next,t),"from":from,"to":next,"t":t,"walking":next != from,"direction":dir}
