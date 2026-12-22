module protocol

import ecs

// Response readers for the editor (non-protocol use). The response is parsed in the request arena:
// the caller must copy the value before the next handle call.

// Whether the response is successful (no error member).
pub fn response_ok(resp string) bool {
	v := parse(resp) or { return false }
	return v.get('error') == none
}

// Error message: the hint (data.hint) if there is one, otherwise message. Empty text for a successful response.
pub fn response_error_message(resp string) string {
	v := parse(resp) or { return '' }
	err := v.get('error') or { return '' }
	if data := err.get('data') {
		if hint := data.get('hint') {
			if hint.is_string() {
				return hint.str()
			}
		}
	}
	msg := err.get('message') or { return '' }
	return msg.str()
}

// The id in a single-entity response (entity.spawn: {"result": {"entity": id}}).
pub fn response_entity(resp string) ?ecs.EntityID {
	v := parse(resp) or { return none }
	res := v.get('result') or { return none }
	ent := res.get('entity') or { return none }
	if !ent.is_number() {
		return none
	}
	return ecs.EntityID(u64(ent.f64()))
}

// In a history.undo/redo response, the new counterpart of the old id (remap: [{old,new}]); otherwise none.
pub fn response_remap(resp string, old ecs.EntityID) ?ecs.EntityID {
	v := parse(resp) or { return none }
	res := v.get('result') or { return none }
	list := res.get('remap') or { return none }
	for i in 0 .. list.len() {
		p := list.at(i) or { continue }
		o := p.get('old') or { continue }
		n := p.get('new') or { continue }
		if ecs.EntityID(u64(o.f64())) == old {
			return ecs.EntityID(u64(n.f64()))
		}
	}
	return none
}
