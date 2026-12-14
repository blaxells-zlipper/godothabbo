extends RefCounted
## React chat widget's original boolean/effect lifecycle, using a native clock.
var typing := false
var deadline := -1.0

func edit(text: String, now: float) -> Variant:
	var next := not text.is_empty()
	if next and deadline < 0: deadline = now+10.0
	if typing == next: return null
	typing = next; return typing

func submit() -> Variant:
	deadline = -1.0
	if not typing: return null
	typing = false; return false

func tick(now: float) -> Variant:
	if deadline < 0 or now < deadline: return null
	deadline = -1.0
	if not typing: return null
	typing = false; return false

func reset() -> void:
	typing = false; deadline = -1.0
