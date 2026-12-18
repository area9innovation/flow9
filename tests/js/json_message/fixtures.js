// Dispatch synchronously to retain the original JS object, including its property descriptors.
// postMessage would structured-clone it before the conversion under test.
function sendJsonMessageFixtures() {
	const send = data => window.dispatchEvent(new MessageEvent('message', { data, origin: 'fixture' }));
	const shared = { label: 'shared' };
	const record = Object.assign(Object.create({ inherited: true }), { b: shared, 2: 'two', a: shared, 1: 'one' });
	Object.defineProperty(record, 'hidden', { value: true });
	send(record);
	const cycle = [];
	let link = cycle;
	for (let i = 0; i < 20; i++) {
		const next = [];
		link.push(next);
		link = next;
	}
	link.push(cycle);
	send(cycle);
	const { Set, WeakSet } = window;
	try {
		window.Set = window.WeakSet = undefined;
		send(cycle);
	} finally {
		window.Set = Set;
		window.WeakSet = WeakSet;
	}
	send({ next: true });
}
