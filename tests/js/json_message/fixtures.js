// Dispatch synchronously to retain the original JS object, including its property descriptors.
// postMessage would structured-clone it before the conversion under test.
function sendJsonMessageFixtures() {
	const send = data => window.dispatchEvent(new MessageEvent('message', { data, origin: 'fixture' }));
	const shared = { label: 'shared' };
	const record = Object.assign(Object.create({ inherited: true }), { b: shared, 2: 'two', a: shared, 1: 'one' });
	Object.defineProperty(record, 'hidden', { value: true });
	send(record);
	const cycle = [];
	cycle.push(cycle);
	send(cycle);
	send({ get broken() { throw new Error('unreadable field'); } });
	send({ next: true });
}
