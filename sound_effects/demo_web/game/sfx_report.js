// The page side of sound_effects/demo_web: the program tells the page the volume of the damage effect each frame, so a browser driver can read what a drag of the slider did
const sfxReportJsImports = {
	sfx_report: {
		report: function (volume) {
			window.sfxDamageVolume = volume;
		},
	},
};
