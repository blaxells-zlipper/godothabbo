extends RefCounted
## Original typing bubble and floating idle Z assets, offsets and clock.
var idle := false
var idle_state := 0
var idle_started := 0.0

func set_idle(value: bool, now: float) -> void:
	if value and not idle: idle_state = 0; idle_started = now
	idle = value

func idle_frame(now: float) -> int:
	# Preserve the original one-frame transition after a long stalled frame.
	if now-idle_started >= 2.0:
		idle_state = 1 if idle_state in [0,2] else 2; idle_started = now
	return 1 if idle_state == 1 else 2

func specifications(typing: bool, posture: String, direction: int, scale: int, now: float) -> Array:
	var small := scale < 48; var addition_scale := 32 if small else 64
	var result: Array = []
	if typing:
		var position := Vector2(3,-42) if small else Vector2(14,-83)
		if posture == "sit": position.y += addition_scale/2.0
		elif posture == "lay": position.y += scale
		result.append({"asset":"avatar_addition_user_typing"+("_small" if small else ""),"position":position,"depth":-.02,"alpha":1.0})
	if idle:
		var right := posmod(direction*45+135,360) in [135,180,225,270]
		var position := Vector2(10 if right else -16,-38) if small else Vector2(22 if right else -30,-70)
		if posture == "sit": position.y += addition_scale/2.0
		elif posture == "lay": position.y += addition_scale*.7
		result.append({"asset":"avatar_addition_user_idle_"+("right" if right else "left")+"_"+str(idle_frame(now))+("_small" if small else ""),"position":position,"depth":-.02,"alpha":1.0})
	return result

func layers(bank, typing: bool, posture: String, direction: int, scale: int, now: float) -> Array:
	var result: Array = []
	for specification in specifications(typing,posture,direction,scale,now):
		var sprite: Dictionary = bank.sprite("bundled/generic","avatar_additions",specification.asset)
		if sprite.is_empty(): continue
		var layer: Dictionary = specification.duplicate()
		layer.texture = sprite.texture; layer.position += sprite.trim
		result.append(layer)
	return result
