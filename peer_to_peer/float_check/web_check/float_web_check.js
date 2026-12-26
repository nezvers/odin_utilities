// The page side of peer_to_peer/float_check/web_check: collects the hashes of the groups and shows them as the title, "FLOAT" and the 16 digit hashes, one per group, the det_math one last
const floatWebCheckImports = {
	float_web_check: {
		report: function (index, count, low, high) {
			window.floatHashes = window.floatHashes || [];
			window.floatHashes[index] = (high >>> 0).toString(16).padStart(8, "0") + (low >>> 0).toString(16).padStart(8, "0");
			if (window.floatHashes.filter(Boolean).length === count) {
				const text = "FLOAT " + window.floatHashes.join(" ");
				document.title = text;
				const out = document.createElement("pre");
				out.id = "result";
				out.textContent = text;
				document.body.appendChild(out);
				console.log(text);
			}
		},
	},
};
