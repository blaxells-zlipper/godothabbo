extends RefCounted
## Validation follows the installed CMS actions, including PHP byte lengths.
static func password(value: Variant, recovery := false) -> bool:
	if not value is String or value.to_utf8_buffer().size() > 4096 or value.to_utf8_buffer().has(0):return false
	if value.to_utf8_buffer().size() < (8 if recovery else 6):return false
	if not recovery:return true
	var upper := false;var lower := false
	for byte in value.to_utf8_buffer():
		upper = upper or (byte >= 65 and byte <= 90);lower = lower or (byte >= 97 and byte <= 122)
	return upper and lower
static func username(value: Variant) -> bool:
	if not value is String or value.length() < 3 or value.length() > 15:return false
	for byte in value.to_utf8_buffer():
		if not ((byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or (byte >= 48 and byte <= 57) or byte in [45,46,95]):return false
	return true
static func email(value: Variant) -> bool:
	if not value is String or value.length() > 254 or value.length() < 3:return false
	# FILTER_VALIDATE_EMAIL accepts quoted ASCII locals and bracketed address
	# literals, but no Unicode conversion or numeric-leading final DNS label.
	for byte in value.to_utf8_buffer():
		if byte < 33 or byte > 126:return false
	var separator: int = value.rfind("@")
	if separator < 1:return false
	var local: String = value.left(separator);var domain: String = value.substr(separator+1)
	if local.length() > 64 or domain.length() > 253:return false
	if local.begins_with('"') and local.ends_with('"'):
		var index := 1
		while index < local.length()-1:
			var character := local.substr(index,1)
			if character == '"':return false
			if character == "\\":index += 1
			if index >= local.length()-1:return false
			index += 1
	else:
		var atom := RegEx.new();atom.compile('^[A-Za-z0-9!#$%&\'*+/=?^_`{|}~-]+(?:\\.[A-Za-z0-9!#$%&\'*+/=?^_`{|}~-]+)*$')
		if atom.search(local) == null:return false
	if domain.begins_with("[") and domain.ends_with("]"):
		var address := domain.substr(1,domain.length()-2)
		if address.begins_with("IPv6:"):return address.trim_prefix("IPv6:").contains(":") and address.trim_prefix("IPv6:").is_valid_ip_address()
		return address.contains(".") and not address.contains(":") and address.is_valid_ip_address()
	var dns := RegEx.new();dns.compile('^(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$')
	return dns.search(domain) != null
static func look(gender: String) -> String:
	return "hr-893-45.hd-600-1.ch-665-64.lg-700-64.sh-725-64" if gender == "F" else "hr-115-42.hd-195-19.ch-3030-82.lg-275-1408.fa-1201.ca-1804-64"

static func registration_password(value: Variant) -> bool:
	if not value is String:return false
	var bytes: PackedByteArray = value.to_utf8_buffer()
	if bytes.size() > 72 or bytes.has(0):return false
	var lowercase := RegEx.create_from_string("\\p{Ll}")
	return lowercase.search_all(value).size() >= 5
