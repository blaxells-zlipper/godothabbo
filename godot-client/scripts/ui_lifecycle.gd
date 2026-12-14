extends RefCounted
## Children remain valid until frame end after their window is queued for free.
## A retired ancestor already makes the entire asynchronous view obsolete.
static func current(node) -> bool:
	if not is_instance_valid(node):return false
	var cursor: Node = node
	while cursor != null:
		if cursor.is_queued_for_deletion() or cursor.get_meta("hitty_retired",false):return false
		cursor = cursor.get_parent()
	return true
static func retire(node) -> void:
	if not is_instance_valid(node):return
	node.set_meta("hitty_retired",true)
	if node is Window:node.hide()
	node.queue_free()
