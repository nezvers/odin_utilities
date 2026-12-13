// The JavaScript side of peer_to_peer/derp_web.odin (the WebSocket to a relay) and peer_to_peer/rtc_web.odin (the WebRTC channel between two pages).
//
//   <script src="p2p.js"></script>                   before odin.js
//   imports = { ...imports, ...p2pJsImports }
//   setP2pWasmMemory(exports.memory)                  once the wasm memory exists
//
// The program polls, nothing calls into it. What arrives is kept in a queue and read as one stream of bytes (a message of the relay is not always one frame).

const P2P_SEND_LIMIT = 1024 * 1024;   // bytes the browser may still hold back before further packets are dropped, as a full network would

let p2pMemory = null;

function setP2pWasmMemory(memory) {
	p2pMemory = memory;
}

const P2P_ICE_WAIT_MS = 2000;        // a description is sent whole: after this it goes with the candidates gathered so far
const P2P_RTC_QUEUE = 1024;           // datagrams kept for the program, more are dropped as a full socket would
const P2P_RTC_MESSAGE = 2048;	// larger than anything a link sends
const P2P_WS_QUEUE_BYTES = 4 * 1024 * 1024;

const p2pChannels = new Map();
let p2pNextChannel = 1;

function p2pText(pointer, length) {
	// a copy: TextDecoder does not take a view of memory that can grow
	return new TextDecoder("utf-8").decode(p2pBytes(pointer, length).slice());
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
			let text = location.hash.slice(1);
			try {
				text = decodeURIComponent(text);
			} catch (error) {
				// a link with a stray "%": not a code, but no reason to stop the page
			}
			const code = new TextEncoder().encode(text);
			const length = Math.min(code.length, capacity);
			p2pBytes(pointer, length).set(code.subarray(0, length));
			return length;
		},
		p2p_rtc_open: function (offerPointer, offerLength, serversPointer, serversLength) {
			if (typeof RTCPeerConnection === "undefined") {
				return 0;
			}
			const offer = p2pText(offerPointer, offerLength);
			const urls = p2pText(serversPointer, serversLength).split(" ").filter((s) => s).map((s) => "stun:" + s);
			let entry;
			try {
				const connection = new RTCPeerConnection({ iceServers: urls.length > 0 ? [{ urls: urls }] : [] });
				const channel = connection.createDataChannel("p2p", { negotiated: true, id: 0, ordered: false, maxRetransmits: 0 });
				channel.binaryType = "arraybuffer";
				entry = { connection: connection, channel: channel, queue: [], local: null, failed: false };
			} catch (error) {
				console.warn("p2p: " + error);
				return 0;
			}
			const connection = entry.connection;
			entry.channel.onmessage = (event) => {
				if (event.data instanceof ArrayBuffer && event.data.byteLength <= P2P_RTC_MESSAGE && entry.queue.length < P2P_RTC_QUEUE) {
					entry.queue.push(new Uint8Array(event.data));
				}
			};
			const publish = () => {
				if (!entry.local && connection.localDescription) {
					entry.local = new TextEncoder().encode(connection.localDescription.sdp);
				}
			};
			connection.onicegatheringstatechange = () => {
				if (connection.iceGatheringState === "complete") {
					publish();
				}
			};
			const described = offer
				? connection.setRemoteDescription({ type: "offer", sdp: offer }).then(() => connection.createAnswer())
				: connection.createOffer();
			described
				.then((description) => connection.setLocalDescription(description))
				.then(() => setTimeout(publish, P2P_ICE_WAIT_MS))
				.catch((error) => {
					console.warn("p2p: " + error);
					entry.failed = true;
				});
			const id = p2pNextChannel++;
			p2pChannels.set(id, entry);
			return id;
		},
		p2p_rtc_local: function (id, pointer, capacity) {
			const entry = p2pChannels.get(id);
			if (!entry || !entry.local || entry.local.length > capacity) {
				return 0;
			}
			p2pBytes(pointer, entry.local.length).set(entry.local);
			return entry.local.length;
		},
		p2p_rtc_answer: function (id, pointer, length) {
			const entry = p2pChannels.get(id);
			if (entry) {
				entry.connection.setRemoteDescription({ type: "answer", sdp: p2pText(pointer, length) }).catch((error) => {
					console.warn("p2p: " + error);
					entry.failed = true;
				});
			}
		},
		p2p_rtc_state: function (id) {
			const entry = p2pChannels.get(id);
			if (!entry || entry.failed || entry.channel.readyState === "closing" || entry.channel.readyState === "closed" ||
				entry.connection.connectionState === "failed" || entry.connection.connectionState === "closed") {
				return 2;
			}
			return entry.channel.readyState === "open" ? 1 : 0;
		},
		p2p_rtc_send: function (id, pointer, length) {
			const entry = p2pChannels.get(id);
			if (entry && entry.channel.readyState === "open" && entry.channel.bufferedAmount < P2P_SEND_LIMIT) {
				entry.channel.send(p2pBytes(pointer, length).slice());
			}
		},
		p2p_rtc_receive: function (id, pointer, capacity) {
			const entry = p2pChannels.get(id);
			while (entry && entry.queue.length > 0) {
				const message = entry.queue.shift();
				if (message.length > 0 && message.length <= capacity) {
					p2pBytes(pointer, message.length).set(message);
					return message.length;
				}
			}
			return 0;
		},
		p2p_rtc_close: function (id) {
			const entry = p2pChannels.get(id);
			if (entry) {
				p2pChannels.delete(id);
				// a moment, so that what was just sent still leaves
				setTimeout(() => entry.connection.close(), 200);
			}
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
			const entry = { socket: socket, queue: [], offset: 0, bytes: 0 };
			socket.onmessage = (event) => {
				if (event.data instanceof ArrayBuffer && event.data.byteLength > 0) {
					entry.queue.push(new Uint8Array(event.data));
					entry.bytes += event.data.byteLength;
					// a hidden tab stops reading: the stream cannot lose a piece, so give the connection up (it is made again)
					if (entry.bytes > P2P_WS_QUEUE_BYTES) {
						entry.queue = [];
						entry.offset = 0;
						entry.bytes = 0;
						socket.onmessage = null;
						socket.close();
					}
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
					entry.bytes -= head.length;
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
