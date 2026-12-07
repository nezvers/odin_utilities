// The JavaScript side of p2p/derp_web.odin: the WebSocket to a relay.
//
//   <script src="p2p.js"></script>                   before odin.js
//   imports = { ...imports, ...p2pJsImports }
//   setP2pWasmMemory(exports.memory)                  once the wasm memory exists
//
// The program polls, nothing calls into it. What arrives is kept in a queue and read as one stream of bytes (a message of the relay is not always one frame).

const P2P_SEND_LIMIT = 256 * 1024;   // bytes the browser may still hold back before further packets are dropped, as a full network would

let p2pMemory = null;

function setP2pWasmMemory(memory) {
	p2pMemory = memory;
}

const p2pSockets = new Map();
let p2pNextSocket = 1;

function p2pBytes(pointer, length) {
	// the memory can grow between calls: take the buffer again every time
	return new Uint8Array(p2pMemory.buffer, pointer, length);
}

const p2pJsImports = {
	p2p_web: {
		p2p_page_share: function (pointer, length) {
			const code = new TextDecoder("utf-8").decode(p2pBytes(pointer, length));
			history.replaceState(null, "", location.pathname + location.search + (code ? "#" + code : ""));
			if (code && navigator.clipboard) {
				navigator.clipboard.writeText(location.href).catch(() => {});
			}
		},
		p2p_page_code: function (pointer, capacity) {
			const code = new TextEncoder().encode(decodeURIComponent(location.hash.slice(1)));
			const length = Math.min(code.length, capacity);
			p2pBytes(pointer, length).set(code.subarray(0, length));
			return length;
		},
		p2p_ws_open: function (urlPointer, urlLength) {
			const url = new TextDecoder("utf-8").decode(p2pBytes(urlPointer, urlLength));
			let socket;
			try {
				socket = new WebSocket(url, "derp");
			} catch (error) {
				console.warn("p2p: " + error);
				return 0;
			}
			socket.binaryType = "arraybuffer";
			const entry = { socket: socket, queue: [], offset: 0 };
			socket.onmessage = (event) => {
				if (event.data instanceof ArrayBuffer && event.data.byteLength > 0) {
					entry.queue.push(new Uint8Array(event.data));
				}
			};
			const id = p2pNextSocket++;
			p2pSockets.set(id, entry);
			return id;
		},
		p2p_ws_state: function (id) {
			const entry = p2pSockets.get(id);
			if (!entry) {
				return 2;
			}
			const state = entry.socket.readyState;
			return state === 0 ? 0 : state === 1 ? 1 : 2;
		},
		p2p_ws_send: function (id, pointer, length) {
			const entry = p2pSockets.get(id);
			if (!entry || entry.socket.readyState !== 1) {
				return 0;
			}
			if (entry.socket.bufferedAmount < P2P_SEND_LIMIT) {
				entry.socket.send(p2pBytes(pointer, length).slice());
			}
			return 1;
		},
		p2p_ws_receive: function (id, pointer, capacity) {
			const entry = p2pSockets.get(id);
			if (!entry) {
				return 0;
			}
			const out = p2pBytes(pointer, capacity);
			let copied = 0;
			while (copied < capacity && entry.queue.length > 0) {
				const head = entry.queue[0];
				const count = Math.min(capacity - copied, head.length - entry.offset);
				out.set(head.subarray(entry.offset, entry.offset + count), copied);
				copied += count;
				entry.offset += count;
				if (entry.offset === head.length) {
					entry.queue.shift();
					entry.offset = 0;
				}
			}
			return copied;
		},
		p2p_ws_close: function (id) {
			const entry = p2pSockets.get(id);
			if (entry) {
				entry.socket.close();
				p2pSockets.delete(id);
			}
		},
	},
};
