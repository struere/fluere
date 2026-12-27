// Everything on the site that is specific to this library.
// Benchmark ids match the first column of the table in docs/DESIGN.md.
export const LIBRARY = {
	id: 'fluere',
	name: 'Fluere',
	title: 'Reactive state for Roblox',
	description: 'Fast, strictly typed, fine-grained reactive state graph for Roblox and Luau.',
	summary:
		'Fluere is a reactive state library for Roblox. Derived values update themselves, effects run once per change, and nothing runs when the result stays the same.',
	gettingStarted: 'Install Fluere, derive values from state, and clean up with scopes.',
	design: 'How changes propagate, how dependencies are tracked, and where the limits are.',
	tabs: ['State & effects', 'Scopes'],
	readings: [
		{ label: 'Write a source', benchmark: 'source_set_unobserved' },
		{ label: 'Write → effect', benchmark: 'source_to_effect' },
		{ label: 'Diamond update', benchmark: 'diamond_1x2x1' },
	],
	benchmarks: {
		source_set_unobserved: 'Write, nothing listening',
		source_to_effect: 'Write to one effect',
		diamond_1x2x1: 'Diamond: 3 computeds',
		diamond_fanout_16: 'Diamond: 16 wide',
		deep_chain_64: 'Chain: 64 deep',
		dynamic_branch_switch: 'Switch dependency',
		batch_16_sources: 'Batch 16 writes',
		effect_create_teardown_1000: 'Create + destroy effect',
	},
	capabilitiesTitle: 'What Fluere guarantees',
	capabilities: [
		{
			title: 'One consistent update',
			text: 'When two derived values share a source, whatever reads both runs once and sees both new values. No effect ever observes a half-updated state.',
		},
		{
			title: 'Work stops early',
			text: 'Computeds are lazy, and a recomputed value that equals the old one ends the update there. Everything downstream stays asleep.',
		},
		{
			title: 'Errors stay contained',
			text: 'A computed remembers its error and hands it to every reader, who may catch it and fall back. An error in one effect is warned with a traceback and does not stop the rest.',
		},
		{
			title: 'Scopes own what you create',
			text: 'Effects, computeds and nested scopes made inside a scope are destroyed with it. Every handle has a Destroy method, so Purgare can own them too.',
		},
	],
};

export const ECOSYSTEM = [
	{ id: 'celer', name: 'Celer', role: 'Networking' },
	{ id: 'nuntiare', name: 'Nuntiare', role: 'Signals' },
	{ id: 'purgare', name: 'Purgare', role: 'Cleanup' },
	{ id: 'servare', name: 'Servare', role: 'Collections' },
	{ id: 'indicare', name: 'Indicare', role: 'Mouse' },
	{ id: 'fluere', name: 'Fluere', role: 'Reactive state' },
	{ id: 'movere', name: 'Movere', role: 'Animation' },
	{ id: 'premere', name: 'Premere', role: 'Input' },
	{ id: 'volvere', name: 'Volvere', role: 'Virtual lists' },
	{ id: 'tingere', name: 'Tingere', role: 'Color' },
	{ id: 'condere', name: 'Condere', role: 'Config' },
];
