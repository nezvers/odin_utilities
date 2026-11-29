// The page side of sound_effects/demo_web: the program tells the page the three settings of the damage effect each frame, so a browser driver can read what a drag of a slider did
const sfxReportJsImports = {
	sfx_report: {
		report: function (volume, retriggerTreshold, pitchIncrement) {
			window.sfxDamage = [volume, retriggerTreshold, pitchIncrement];
		},
	},
};
