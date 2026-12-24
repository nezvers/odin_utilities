// The JavaScript side of gaussian_splats/demo_common/load_file_js.odin: a file read in ranges from the server of the page, for a chunked splat file
// (`.splatc`) that is far bigger than a page can hold.
//
//   <script src="splat_stream.js"></script>            before odin.js
//   imports = { ...imports, ...splatStreamJsImports }
//   setSplatStreamWasmMemory(exports.memory)           once the wasm memory exists
//
// A fetch cannot be waited for inside a frame, so the program polls: `splat_stream_read` answers 1 (the bytes were copied), 0 (not here yet, the
// pages it needs are requested now) or -1 (the server has no such file or no ranges). The file is kept in pages of 128 KiB, the most recently used
// PAGES_KEPT of them, so the memory of the page stays bounded whatever the size of the file. A server that ignores the Range header sends the
// whole file with status 200: the page slices what it needs out of that answer and the stream is then only as good as one download.

// A page is 128 KiB unless the page that hosts the module says another size before it loads (`window.splatStreamPageBytes`, what the measurements of
// tool/web_stream use); the memory kept stays 96 MiB whatever the size. 1 MiB was too coarse for the packed file: with the read ahead a request pulled in
// about a third of the whole file (measured on a 1 MB/s link: 33 s at 1 MiB, 17 s at 256 KiB, 13 s at 128 KiB).
// The requests in flight (24) hide the latency of the small pages; a server on HTTP/1.1 still lets the browser run only 6 at a time.
const SPLAT_STREAM_PAGE = window.splatStreamPageBytes ?? 128 * 1024;
const SPLAT_STREAM_PAGES_KEPT = Math.floor((96 * 1024 * 1024) / SPLAT_STREAM_PAGE);
const SPLAT_STREAM_REQUESTS = window.splatStreamRequests ?? 24;
// Pages read beyond the ones a read asks for. 0: with the graphics card (a headless browser in software GL draws too slowly to say anything) and a view that no
// longer asks for more than it needs (demo `fill`), a read ahead only put bytes on the wire: bonsai view complete at 1 MB/s 6.0 s with 0, 8.5 with 1, 13.1 with 3
// pages, at 4 MB/s 2.4 s against 4.0 s; only a very long delay (300 ms) gave 3 a small win on the Lego file (2.8 s against 3.2 s). A chunk's prefix grows block by block
// through a contiguous range and a block waits for the one before it, which is what a read ahead was for (a simulated latency of 6 frames: 20 frames to 60 000 splats, 40 without).
const SPLAT_STREAM_READ_AHEAD = 0;

let splatStreamMemory = null;
let splatStreamFiles = [];
let splatStreamClock = 0;

function setSplatStreamWasmMemory(memory) {
	splatStreamMemory = memory;
}

function splatStreamString(pointer, length) {
	return new TextDecoder("utf-8").decode(new Uint8Array(splatStreamMemory.buffer, pointer, length));
}

// `speculative`: nobody asked for this page yet, so a refusal (past the end of the file) is not a failure of the file
function splatStreamRequest(file, page, speculative) {
	file.pending.add(page);
	file.inFlight += 1;
	const first = page * SPLAT_STREAM_PAGE;
	fetch(file.url, { headers: { Range: `bytes=${first}-${first + SPLAT_STREAM_PAGE - 1}` }, cache: "no-store" }).then((response) => {
		if (response.status === 206) {
			const total = /\/(\d+)$/.exec(response.headers.get("Content-Range") || "");
			if (total) {
				file.size = Number(total[1]); // read ahead stops at the end: a page past it would be answered 416 and logged as an error
			}
			window.splatStreamRangeAnswers = (window.splatStreamRangeAnswers || 0) + 1; // a check can tell a server that answers ranges from one that sends the whole file
			return response.arrayBuffer().then((buffer) => new Uint8Array(buffer));
		}
		if (response.status === 200) {
			return response.arrayBuffer().then((buffer) => new Uint8Array(buffer).slice(first, first + SPLAT_STREAM_PAGE));
		}
		throw new Error(`status ${response.status}`);
	}).then((bytes) => {
		file.pages.set(page, { bytes, used: ++splatStreamClock });
		splatStreamEvict(file);
	}).catch((error) => {
		if (speculative) {
			return;
		}
		console.error("splat_stream: could not read", file.url, error);
		file.failed = true;
	}).finally(() => {
		file.pending.delete(page);
		file.inFlight -= 1;
		window.splatStreamPagesLoaded = (window.splatStreamPagesLoaded || 0) + 1;
	});
}

// Until the first picture is drawn, a read shorter than a page (a small chunk of the nearest view, or the header) is served from granules of 16 KiB
// instead of whole pages: the chunks of a view are many and small and scattered in the file, so a 128 KiB page for each of them put 4.8 MB on the wire
// for 250 KB of splats (bonsai, 4 MB/s). The granules a read is missing are fetched as one range; the demo's reads change length with its byte budget,
// so what is kept is whole granules, never an exact range.
const SPLAT_STREAM_GRANULE = 16 * 1024;

function splatStreamRequestSmall(file, first, last) {
	for (let g = first; g <= last; g++) {
		file.smallPending.add(g);
	}
	file.inFlight += 1;
	const start = first * SPLAT_STREAM_GRANULE;
	const end = (last + 1) * SPLAT_STREAM_GRANULE;
	fetch(file.url, { headers: { Range: `bytes=${start}-${end - 1}` }, cache: "no-store" }).then((response) => {
		if (response.status === 206) {
			const total = /\/(\d+)$/.exec(response.headers.get("Content-Range") || "");
			if (total) {
				file.size = Number(total[1]);
			}
			window.splatStreamRangeAnswers = (window.splatStreamRangeAnswers || 0) + 1;
			return response.arrayBuffer().then((buffer) => new Uint8Array(buffer));
		}
		if (response.status === 200) {
			return response.arrayBuffer().then((buffer) => new Uint8Array(buffer).slice(start, end));
		}
		throw new Error(`status ${response.status}`);
	}).then((bytes) => {
		for (let g = first; g <= last; g++) {
			file.small.set(g, bytes.subarray((g - first) * SPLAT_STREAM_GRANULE, (g - first + 1) * SPLAT_STREAM_GRANULE));
		}
	}).catch((error) => {
		console.error("splat_stream: could not read", file.url, error);
		file.failed = true;
	}).finally(() => {
		for (let g = first; g <= last; g++) {
			file.smallPending.delete(g);
		}
		file.inFlight -= 1;
		window.splatStreamPagesLoaded = (window.splatStreamPagesLoaded || 0) + 1;
	});
}

// Gives up the least recently used pages beyond the limit
function splatStreamEvict(file) {
	while (file.pages.size > SPLAT_STREAM_PAGES_KEPT) {
		let oldest = -1;
		let oldestUsed = Infinity;
		for (const [page, entry] of file.pages) {
			if (entry.used < oldestUsed) {
				oldest = page;
				oldestUsed = entry.used;
			}
		}
		file.pages.delete(oldest);
	}
}

const splatStreamJsImports = {
	splat_stream: {
		splat_stream_open: function (urlPointer, urlLength) {
			if (!window.splatStreamOpenedAt) {
				window.splatStreamOpenedAt = performance.now(); // the clock of "the first picture" (tool/web_stream --measure)
			}
			splatStreamFiles.push({ url: splatStreamString(urlPointer, urlLength), pages: new Map(), pending: new Set(), small: new Map(), smallPending: new Set(), inFlight: 0, failed: false, size: 0 });
			return splatStreamFiles.length; // 0 is "no file"
		},

		// 1 copied, 0 not yet, -1 failed. The offset is a double: an i64 would arrive as a BigInt.
		splat_stream_read: function (handle, offset, pointer, length) {
			const file = splatStreamFiles[handle - 1];
			if (!file || file.failed) {
				return -1;
			}
			const firstPage = Math.floor(offset / SPLAT_STREAM_PAGE);
			const lastPage = Math.floor((offset + length - 1) / SPLAT_STREAM_PAGE);
			let ready = true;
			for (let page = firstPage; page <= lastPage; page++) {
				if (!file.pages.has(page)) {
					ready = false;
					break;
				}
			}
			if (!ready && length < SPLAT_STREAM_PAGE && window.splatStreamFirstPictureMs === undefined) {
				const first = Math.floor(offset / SPLAT_STREAM_GRANULE);
				const last = Math.floor((offset + length - 1) / SPLAT_STREAM_GRANULE);
				let missingFirst = -1;
				let missingLast = -1;
				for (let g = first; g <= last; g++) {
					if (!file.small.has(g) && !file.smallPending.has(g)) {
						if (missingFirst < 0) {
							missingFirst = g;
						}
						missingLast = g;
					}
				}
				if (missingFirst >= 0 && file.inFlight < SPLAT_STREAM_REQUESTS) {
					splatStreamRequestSmall(file, missingFirst, missingLast);
				}
				for (let g = first; g <= last; g++) {
					if (!file.small.has(g)) {
						return 0;
					}
				}
				const target = new Uint8Array(splatStreamMemory.buffer, pointer, length);
				let done = 0;
				for (let g = first; g <= last; g++) {
					const bytes = file.small.get(g);
					const from = Math.max(offset, g * SPLAT_STREAM_GRANULE) - g * SPLAT_STREAM_GRANULE;
					const count = Math.min(length - done, bytes.length - from);
					if (count <= 0) {
						return -1; // the file ends before the range does
					}
					target.set(bytes.subarray(from, from + count), done);
					done += count;
				}
				return done === length ? 1 : -1;
			}
			if (window.splatStreamFirstPictureMs !== undefined && file.small.size > 0) {
				file.small.clear(); // the first picture is out: pages from here on
			}
			for (let page = firstPage; page <= lastPage; page++) {
				if (!file.pages.has(page) && !file.pending.has(page) && file.inFlight < SPLAT_STREAM_REQUESTS) {
					splatStreamRequest(file, page, false);
				}
			}
			if (!ready) {
				const ahead = window.splatStreamReadAhead ?? SPLAT_STREAM_READ_AHEAD;
				for (let page = lastPage + 1; page <= lastPage + ahead; page++) {
					if (!file.pages.has(page) && !file.pending.has(page) && file.inFlight < SPLAT_STREAM_REQUESTS && page * SPLAT_STREAM_PAGE < file.size) {
						splatStreamRequest(file, page, true);
					}
				}
				return 0;
			}
			const target = new Uint8Array(splatStreamMemory.buffer, pointer, length);
			let done = 0;
			for (let page = firstPage; page <= lastPage; page++) {
				const entry = file.pages.get(page);
				entry.used = ++splatStreamClock;
				const from = Math.max(offset, page * SPLAT_STREAM_PAGE) - page * SPLAT_STREAM_PAGE;
				const count = Math.min(length - done, entry.bytes.length - from);
				if (count <= 0) {
					return -1; // the file ends before the range does
				}
				target.set(entry.bytes.subarray(from, from + count), done);
				done += count;
			}
			return done === length ? 1 : -1;
		},

		// A page that hosts the demo asks for the streamed file by setting `window.splatStreamAutostart = true` (the check of tool/web_stream does): read once.
		splat_stream_autostart: function () {
			const asked = window.splatStreamAutostart === true;
			window.splatStreamAutostart = false;
			return asked ? 1 : 0;
		},

		// The demo draws its first picture of the streamed file: when, and how many pages and bytes had arrived (tool/web_stream --measure reads them)
		splat_stream_first_picture: function () {
			if (window.splatStreamFirstPictureMs === undefined) {
				window.splatStreamFirstPictureMs = performance.now() - (window.splatStreamOpenedAt || 0);
				window.splatStreamFirstPicturePages = window.splatStreamPagesLoaded || 0;
				window.splatStreamFirstPictureBytes = performance.getEntriesByType("resource").filter((e) => e.name.includes("splatc")).reduce((n, e) => n + e.encodedBodySize, 0);
			}
		},

		splat_stream_settled: function () {
			if (window.splatStreamSettledMs === undefined) {
				window.splatStreamSettledMs = performance.now() - (window.splatStreamOpenedAt || 0);
				window.splatStreamSettledBytes = performance.getEntriesByType("resource").filter((e) => e.name.includes("splatc")).reduce((n, e) => n + e.encodedBodySize, 0);
			}
		},

		splat_stream_close: function (handle) {
			splatStreamFiles[handle - 1] = null;
		},
	},
};
