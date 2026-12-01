// Turns a downloaded avatar into the small .glb the app ships as its mascot
// (client/mascot/mascot.glb). Reads VRM 0.x (.vrm), .glb and .gltf (with its
// .bin and texture files, e.g. a Sketchfab "glTF" download).
//
//   - The humanoid bones are found (from VRM, or by name: Mixamo, VRoid,
//     VRChat/Cats, Blender incl. Rigify, MMD) and written to
//     asset.extras.humanoid ("leftUpperArm": "<node name>"): the app poses the
//     avatar by them.
//   - Rigs whose deforming bones hang off control bones (Rigify exports: arms
//     under ORG-shoulder, legs under a control spine) get those bones moved
//     under the right humanoid bone (same rest position), and the bones that
//     deform nothing are dropped.
//   - Expression morph targets get standard names (joy, fun, sorrow, angry,
//     blink, blink_l, blink_r, a, i, u, e, o) where they can be recognised.
//   - Dropped: animations, extra UV sets, tangents, normal/metal/occlusion/
//     emissive maps, morph-target normals, and (unless --keep-morphs) morph
//     targets that aren't a known expression; the rest become sparse. Bone
//     weights are stored as bytes.
//   - Colour textures are scaled down (--max-texture, default 1024; needs
//     Windows PowerShell): JPEG for opaque materials, PNG otherwise.
//
//   node tools/slim_avatar.js <in.vrm|.glb|.gltf> <out.glb> [--max-texture 1024]
//       [--unlit] [--map leftUpperArm=NodeName ...] [--source "credit text"]
//       [--license "CC-BY-4.0"] [--author "name"]
//   node tools/slim_avatar.js <in> --info      (just print what it finds)
const fs = require('fs');
const path = require('path');
const os = require('os');
const cp = require('child_process');

// ---------------------------------------------------------------- arguments
const args = process.argv.slice(2);
const opt = (name, flag) => {
	const i = args.indexOf(name);
	if (i < 0) return null;
	if (flag) {
		args.splice(i, 1);
		return true;
	}
	const v = args[i + 1];
	args.splice(i, 2);
	return v;
};
const maps = [];
for (let i = args.indexOf('--map'); i >= 0; i = args.indexOf('--map')) {
	maps.push(args[i + 1]);
	args.splice(i, 2);
}
const maxTexture = parseInt(opt('--max-texture') || '1024', 10);
const unlit = opt('--unlit', true);
const keepMorphs = opt('--keep-morphs', true);
const infoOnly = opt('--info', true);
const source = opt('--source');
const licenseArg = opt('--license');
const authorArg = opt('--author');
const [inPath, outPath] = args;
if (!inPath || (!outPath && !infoOnly)) {
	console.error('usage: node tools/slim_avatar.js <in.vrm|.glb|.gltf> <out.glb> [--max-texture N] [--unlit] [--map bone=Node] [--source text] [--license id] [--author name]');
	process.exit(2);
}

// ---------------------------------------------------------------- reading
const dir = path.dirname(inPath);
const loadUri = (uri) => {
	if (uri.startsWith('data:')) return Buffer.from(uri.slice(uri.indexOf(',') + 1), 'base64');
	return fs.readFileSync(path.join(dir, decodeURIComponent(uri)));
};
let gltf;
const buffers = [];
if (path.extname(inPath).toLowerCase() === '.gltf') {
	gltf = JSON.parse(fs.readFileSync(inPath, 'utf8'));
	for (const b of gltf.buffers || []) buffers.push(loadUri(b.uri));
} else {
	const glb = fs.readFileSync(inPath);
	if (glb.readUInt32LE(0) !== 0x46546c67) throw new Error('not a .glb/.vrm file: ' + inPath);
	let off = 12;
	let bin = null;
	while (off < glb.length) {
		const len = glb.readUInt32LE(off);
		const type = glb.readUInt32LE(off + 4);
		const data = glb.slice(off + 8, off + 8 + len);
		if (type === 0x4e4f534a) gltf = JSON.parse(data.toString('utf8'));
		else if (type === 0x004e4942) bin = data;
		off += 8 + len;
	}
	for (const [i, b] of (gltf.buffers || []).entries()) buffers.push(i === 0 && !b.uri ? bin : loadUri(b.uri));
}
const viewBytes = (i) => {
	const bv = gltf.bufferViews[i];
	return buffers[bv.buffer || 0].slice(bv.byteOffset || 0, (bv.byteOffset || 0) + bv.byteLength);
};
const imageBytes = (img) => (img.bufferView !== undefined ? viewBytes(img.bufferView) : loadUri(img.uri));
const imageMime = (img) => img.mimeType || (/\.jpe?g$/i.test(img.uri || '') ? 'image/jpeg' : 'image/png');
const vrm = gltf.extensions && gltf.extensions.VRM;

// ---------------------------------------------------------------- accessors, matrices
const NCOMP = { SCALAR: 1, VEC2: 2, VEC3: 3, VEC4: 4, MAT4: 16 };
const CSIZE = { 5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4 };
const overrides = new Map(); // accessor index -> {bytes, componentType, count, target}
function readAccessor(i) {
	const a = gltf.accessors[i];
	const n = NCOMP[a.type];
	const cs = CSIZE[a.componentType];
	const out = new Array(a.count * n).fill(0);
	if (a.bufferView === undefined) return out;
	const bv = gltf.bufferViews[a.bufferView];
	const buf = buffers[bv.buffer || 0];
	const stride = bv.byteStride || n * cs;
	const base = (bv.byteOffset || 0) + (a.byteOffset || 0);
	for (let v = 0; v < a.count; v++) {
		for (let c = 0; c < n; c++) {
			const o = base + v * stride + c * cs;
			let x;
			switch (a.componentType) {
				case 5120: x = buf.readInt8(o); break;
				case 5121: x = buf.readUInt8(o); break;
				case 5122: x = buf.readInt16LE(o); break;
				case 5123: x = buf.readUInt16LE(o); break;
				case 5125: x = buf.readUInt32LE(o); break;
				default: x = buf.readFloatLE(o);
			}
			if (a.normalized && a.componentType === 5121) x /= 255;
			if (a.normalized && a.componentType === 5123) x /= 65535;
			out[v * n + c] = x;
		}
	}
	return out;
}
function pack(values, componentType) {
	const b = Buffer.alloc(values.length * CSIZE[componentType]);
	values.forEach((x, k) => {
		if (componentType === 5121) b.writeUInt8(x, k);
		else if (componentType === 5123) b.writeUInt16LE(x, k * 2);
		else if (componentType === 5125) b.writeUInt32LE(x, k * 4);
		else b.writeFloatLE(x, k * 4);
	});
	return b;
}
// 4x4 matrices, column-major (as glTF stores them).
const M = {
	ident: () => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
	mul(a, b) {
		const o = new Array(16).fill(0);
		for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) for (let k = 0; k < 4; k++) o[c * 4 + r] += a[k * 4 + r] * b[c * 4 + k];
		return o;
	},
	trs(t, q, s) {
		t = t || [0, 0, 0];
		q = q || [0, 0, 0, 1];
		s = s || [1, 1, 1];
		const [x, y, z, w] = q;
		return [
			(1 - 2 * (y * y + z * z)) * s[0], 2 * (x * y + z * w) * s[0], 2 * (x * z - y * w) * s[0], 0,
			2 * (x * y - z * w) * s[1], (1 - 2 * (x * x + z * z)) * s[1], 2 * (y * z + x * w) * s[1], 0,
			2 * (x * z + y * w) * s[2], 2 * (y * z - x * w) * s[2], (1 - 2 * (x * x + y * y)) * s[2], 0,
			t[0], t[1], t[2], 1,
		];
	},
	inv(m) {
		const [a00, a01, a02, a03, a10, a11, a12, a13, a20, a21, a22, a23, a30, a31, a32, a33] = m;
		const b00 = a00 * a11 - a01 * a10, b01 = a00 * a12 - a02 * a10, b02 = a00 * a13 - a03 * a10;
		const b03 = a01 * a12 - a02 * a11, b04 = a01 * a13 - a03 * a11, b05 = a02 * a13 - a03 * a12;
		const b06 = a20 * a31 - a21 * a30, b07 = a20 * a32 - a22 * a30, b08 = a20 * a33 - a23 * a30;
		const b09 = a21 * a32 - a22 * a31, b10 = a21 * a33 - a23 * a31, b11 = a22 * a33 - a23 * a32;
		const det = 1 / (b00 * b11 - b01 * b10 + b02 * b09 + b03 * b08 - b04 * b07 + b05 * b06);
		return [
			(a11 * b11 - a12 * b10 + a13 * b09) * det, (a02 * b10 - a01 * b11 - a03 * b09) * det,
			(a31 * b05 - a32 * b04 + a33 * b03) * det, (a22 * b04 - a21 * b05 - a23 * b03) * det,
			(a12 * b08 - a10 * b11 - a13 * b07) * det, (a00 * b11 - a02 * b08 + a03 * b07) * det,
			(a32 * b02 - a30 * b05 - a33 * b01) * det, (a20 * b05 - a22 * b02 + a23 * b01) * det,
			(a10 * b10 - a11 * b08 + a13 * b06) * det, (a01 * b08 - a00 * b10 - a03 * b06) * det,
			(a30 * b04 - a31 * b02 + a33 * b00) * det, (a21 * b02 - a20 * b04 - a23 * b00) * det,
			(a11 * b07 - a10 * b09 - a12 * b06) * det, (a00 * b09 - a01 * b07 + a02 * b06) * det,
			(a31 * b01 - a30 * b03 - a32 * b00) * det, (a20 * b03 - a21 * b01 + a22 * b00) * det,
		];
	},
};
const localMatrix = (n) => n.matrix || M.trs(n.translation, n.rotation, n.scale);

// ---------------------------------------------------------------- humanoid bones
const joints = new Set();
for (const s of gltf.skins || []) for (const j of s.joints) joints.add(j);
const humanoid = {};
if (vrm) {
	for (const b of vrm.humanoid.humanBones) humanoid[b.bone] = gltf.nodes[b.node].name;
} else {
	Object.assign(humanoid, guessHumanoid());
}
for (const m of maps) {
	const [bone, node] = m.split('=');
	humanoid[bone] = node;
}

function guessHumanoid() {
	const TYPES = [
		['upperChest', /^(upperchest|spine2|chest2|上半身3)$/],
		['chest', /^(chest|spine1|上半身2)$/],
		['spine', /^(spine|上半身|torso|abdomen)$/],
		['hips', /^(hips?|pelvis|下半身)$/],
		['neck', /^(neck|neck1|首)$/],
		['head', /^(head|頭)$/],
		['Shoulder', /^(shoulder|clavicle|collar|肩)$/],
		['UpperArm', /^(upperarm|uparm|arm|腕)$/],
		['LowerArm', /^(lowerarm|forearm|elbow|ひじ)$/],
		['Hand', /^(hand|wrist|手首)$/],
		['UpperLeg', /^(upperleg|upleg|thigh|足)$/],
		['LowerLeg', /^(lowerleg|calf|shin|knee|ひざ)$/],
		['Foot', /^(foot|ankle|足首)$/],
		['Toes', /^(toes?|toebase|ball|つま先)$/],
		['Eye', /^(eye|目)$/],
	];
	const found = {};
	const nodes = [...joints].map((i) => [i, gltf.nodes[i].name || '']);
	const hasUpLeg = nodes.some(([, n]) => /upleg/i.test(n));
	// Sketchfab adds "_<number>" to every node name.
	const numbered = nodes.filter(([, n]) => /_\d+$/.test(n)).length >= nodes.length * 0.8;
	// Blender Rigify: only the DEF- bones deform; spine, spine.001 ... spine.006
	// are hips, spine, chest, upper chest, neck, (neck), head.
	const rigify = nodes.some(([, n]) => /^DEF-/.test(n.replace(/^.*[:|]/, '')));
	for (const [, name] of nodes) {
		let n = name.replace(/^.*[:|]/, '');
		if (numbered) n = n.replace(/_\d+$/, '');
		if (rigify) {
			if (!/^DEF-/.test(n)) continue;
			n = n.slice(4);
			const sp = n.match(/^spine(?:\.(\d{3}))?$/i);
			if (sp) {
				const b = ['hips', 'spine', 'chest', 'upperChest', 'neck', null, 'head'][sp[1] ? parseInt(sp[1], 10) : 0];
				if (b && !(b in found)) found[b] = name;
				continue;
			}
		} else {
			n = n.replace(/^(j_bip_|def[-_]|bip0?1[ _]?|cc_base_)/i, '');
		}
		let side = '';
		let m;
		if (/左/.test(n)) [side, n] = ['left', n.replace('左', '')];
		else if (/右/.test(n)) [side, n] = ['right', n.replace('右', '')];
		else if ((m = n.match(/^(left|right)[ _.]?/i))) [side, n] = [m[1].toLowerCase(), n.slice(m[0].length)];
		else if ((m = n.match(/[ _.]?(left|right)$/i))) [side, n] = [m[1].toLowerCase(), n.slice(0, n.length - m[0].length)];
		else if ((m = n.match(/^([lr])[ _.]/i))) [side, n] = [m[1].toLowerCase() === 'l' ? 'left' : 'right', n.slice(2)];
		else if ((m = n.match(/[ _.]([lr])$/i))) [side, n] = [m[1].toLowerCase() === 'l' ? 'left' : 'right', n.slice(0, -2)];
		else if ((m = n.match(/^c[ _.]/i))) n = n.slice(2);
		const key = n.toLowerCase().replace(/[ _.\-]/g, '');
		// Mixamo "LeftLeg" is the lower leg (next to "LeftUpLeg"); elsewhere "leg" is the thigh.
		const t = key === 'leg' ? (hasUpLeg ? 'LowerLeg' : 'UpperLeg') : (TYPES.find(([, re]) => re.test(key)) || [])[0];
		if (!t) continue;
		const central = t[0] === t[0].toLowerCase();
		if (central !== (side === '')) continue;
		const bone = central ? t : side + t;
		if (!(bone in found)) found[bone] = name;
	}
	return found;
}

// ---------------------------------------------------------------- a clean bone hierarchy
// Each humanoid bone must hang (directly or not) under its humanoid parent,
// or turning her body leaves her arms behind. Moved bones keep their rest
// position (their skin's inverse bind matrices stay valid).
const HUMAN_PARENTS = {
	spine: ['hips'], chest: ['spine', 'hips'], upperChest: ['chest', 'spine'],
	neck: ['upperChest', 'chest', 'spine'], head: ['neck', 'upperChest', 'chest'],
};
for (const side of ['left', 'right']) {
	Object.assign(HUMAN_PARENTS, {
		[side + 'Shoulder']: ['upperChest', 'chest', 'spine'],
		[side + 'UpperArm']: [side + 'Shoulder', 'upperChest', 'chest', 'spine'],
		[side + 'LowerArm']: [side + 'UpperArm'],
		[side + 'Hand']: [side + 'LowerArm'],
		[side + 'UpperLeg']: ['hips'],
		[side + 'LowerLeg']: [side + 'UpperLeg'],
		[side + 'Foot']: [side + 'LowerLeg'],
		[side + 'Toes']: [side + 'Foot'],
		[side + 'Eye']: ['head'],
	});
}
function fixHierarchy() {
	if (!gltf.skins || !gltf.skins.length) return;
	const parent = new Map();
	gltf.nodes.forEach((n, i) => (n.children || []).forEach((c) => parent.set(c, i)));
	const globals = new Map();
	const G = (i) => {
		if (!globals.has(i)) {
			const p = parent.get(i);
			globals.set(i, M.mul(p === undefined ? M.ident() : G(p), localMatrix(gltf.nodes[i])));
		}
		return globals.get(i);
	};
	gltf.nodes.forEach((_, i) => G(i));
	const isAncestor = (a, b) => {
		for (let p = parent.get(b); p !== undefined; p = parent.get(p)) if (p === a) return true;
		return false;
	};
	const moved = [];
	const moveUnder = (i, p) => {
		const old = parent.get(i);
		if (old !== undefined) gltf.nodes[old].children = gltf.nodes[old].children.filter((c) => c !== i);
		else for (const sc of gltf.scenes || []) sc.nodes = sc.nodes.filter((c) => c !== i);
		(gltf.nodes[p].children = gltf.nodes[p].children || []).push(i);
		parent.set(i, p);
		const n = gltf.nodes[i];
		n.matrix = M.mul(M.inv(G(p)), G(i));
		delete n.translation;
		delete n.rotation;
		delete n.scale;
		moved.push(n.name + ' -> ' + gltf.nodes[p].name);
	};
	const nodeOf = {};
	for (const [b, name] of Object.entries(humanoid)) {
		const i = gltf.nodes.findIndex((n) => n.name === name);
		if (i >= 0) nodeOf[b] = i;
	}
	for (const [b, parents] of Object.entries(HUMAN_PARENTS)) {
		if (!(b in nodeOf)) continue;
		const p = parents.find((x) => x in nodeOf);
		if (p !== undefined && !isAncestor(nodeOf[p], nodeOf[b])) moveUnder(nodeOf[b], nodeOf[p]);
	}

	// Which joints deform the mesh at all.
	const deform = new Set();
	gltf.nodes.forEach((n) => {
		if (n.skin === undefined || n.mesh === undefined) return;
		const sj = gltf.skins[n.skin].joints;
		for (const p of gltf.meshes[n.mesh].primitives) {
			for (let k = 0; p.attributes['JOINTS_' + k] !== undefined; k++) {
				const js = readAccessor(p.attributes['JOINTS_' + k]);
				const ws = readAccessor(p.attributes['WEIGHTS_' + k]);
				js.forEach((j, x) => {
					if (ws[x] > 0) deform.add(sj[j]);
				});
			}
		}
	});
	const humanNodes = new Set(Object.values(nodeOf));
	const keep = new Set([...deform, ...humanNodes]);
	// Deforming bones with nothing that deforms above them (Rigify eyes under
	// face controls): under the nearest humanoid bone.
	const pos = (i) => G(i).slice(12, 15);
	for (const d of deform) {
		if (humanNodes.has(d)) continue;
		let ok = false;
		for (let p = parent.get(d); p !== undefined; p = parent.get(p)) if (keep.has(p)) ok = true;
		if (ok || !humanNodes.size) continue;
		let best;
		let bestDist = Infinity;
		for (const h of humanNodes) {
			if (isAncestor(d, h)) continue;
			const [a, c] = [pos(d), pos(h)];
			const dist = Math.hypot(a[0] - c[0], a[1] - c[1], a[2] - c[2]);
			if (dist < bestDist) [best, bestDist] = [h, dist];
		}
		if (best !== undefined) moveUnder(d, best);
	}

	// Drop joints that neither deform nor lead to one that does.
	const jointSet = new Set(gltf.skins.flatMap((sk) => sk.joints));
	const keepJ = new Set();
	for (const k of keep) for (let i = k; i !== undefined; i = parent.get(i)) if (jointSet.has(i)) keepJ.add(i);
	const keepNode = (i) => !jointSet.has(i) || keepJ.has(i);
	if (jointSet.size === keepJ.size) {
		if (moved.length) console.log('moved bones: ' + moved.join(', '));
		return;
	}
	gltf.nodes.forEach((n, i) => {
		if (!keepNode(i)) return;
		let p = parent.get(i);
		if (p === undefined || keepNode(p)) return;
		while (p !== undefined && !keepNode(p)) p = parent.get(p);
		if (p !== undefined) moveUnder(i, p);
	});
	const newIndex = new Map();
	const nodes = [];
	gltf.nodes.forEach((n, i) => {
		if (keepNode(i)) {
			newIndex.set(i, nodes.length);
			nodes.push(n);
		}
	});
	for (const n of nodes) {
		if (n.children) n.children = n.children.filter((c) => newIndex.has(c)).map((c) => newIndex.get(c));
		if (n.children && !n.children.length) delete n.children;
	}
	for (const sc of gltf.scenes || []) sc.nodes = sc.nodes.filter((c) => newIndex.has(c)).map((c) => newIndex.get(c));
	for (const [si, sk] of gltf.skins.entries()) {
		const posMap = new Map();
		const joints2 = [];
		sk.joints.forEach((j, x) => {
			if (newIndex.has(j)) {
				posMap.set(x, joints2.length);
				joints2.push(newIndex.get(j));
			}
		});
		if (sk.inverseBindMatrices !== undefined) {
			const ibm = readAccessor(sk.inverseBindMatrices);
			const out = [];
			sk.joints.forEach((j, x) => {
				if (posMap.has(x)) out.push(...ibm.slice(x * 16, x * 16 + 16));
			});
			overrides.set(sk.inverseBindMatrices, { bytes: pack(out, 5126), componentType: 5126, count: joints2.length });
		}
		sk.joints = joints2;
		if (sk.skeleton !== undefined) {
			let r = sk.skeleton;
			while (r !== undefined && !newIndex.has(r)) r = parent.get(r);
			if (r === undefined) delete sk.skeleton;
			else sk.skeleton = newIndex.get(r);
		}
		gltf.nodes.forEach((n) => {
			if (n.skin !== si || n.mesh === undefined) return;
			for (const p of gltf.meshes[n.mesh].primitives) {
				for (let k = 0; p.attributes['JOINTS_' + k] !== undefined; k++) {
					const acc = p.attributes['JOINTS_' + k];
					if (overrides.has(acc)) continue;
					const js = readAccessor(acc).map((j) => (posMap.has(j) ? posMap.get(j) : 0));
					const type = joints2.length > 256 ? 5123 : 5121;
					overrides.set(acc, { bytes: pack(js, type), componentType: type, count: gltf.accessors[acc].count });
				}
			}
		});
	}
	gltf.nodes = nodes;
	console.log('moved bones: ' + (moved.join(', ') || 'none'));
	console.log('dropped ' + (jointSet.size - keepJ.size) + ' bones that deform nothing; ' + keepJ.size + ' left');
}

// ---------------------------------------------------------------- expressions
const EXPRESSIONS = [
	['blink', /^(vrc\.)?blink$|^blink_?both$|^eyes?_?close[ds]?$|^fcl_eye_close$|^まばたき$/i],
	['blink_l', /^blink_?l(eft)?$|^wink_?l(eft)?$|^fcl_eye_close_l$|^ウィンク$/i],
	['blink_r', /^blink_?r(ight)?$|^wink_?r(ight)?$|^fcl_eye_close_r$|^ウィンク右$/i],
	['joy', /^joy$|^smile$|^happy$|^fcl_all_joy$|^笑い$/i],
	['fun', /^fun$|^fcl_all_fun$|^にこり$/i],
	['sorrow', /^sorrow$|^sad$|^fcl_all_sorrow$|^困る$/i],
	['angry', /^angry$|^anger$|^fcl_all_angry$|^怒り$/i],
	['a', /^(vrc\.v_)?aa?$|^mouth_?a$|^fcl_mth_a$|^あ$/i],
	['i', /^(vrc\.v_)?ih?$|^mouth_?i$|^fcl_mth_i$|^い$/i],
	['u', /^(vrc\.v_)?ou?$|^vrc\.v_u$|^mouth_?u$|^fcl_mth_u$|^う$/i],
	['e', /^(vrc\.v_)?e$|^mouth_?e$|^fcl_mth_e$|^え$/i],
	['o', /^(vrc\.v_)?oh$|^mouth_?o$|^fcl_mth_o$|^お$/i],
];
for (const [mi, mesh] of (gltf.meshes || []).entries()) {
	const count = mesh.primitives[0].targets ? mesh.primitives[0].targets.length : 0;
	if (!count) continue;
	const old = (mesh.extras && mesh.extras.targetNames) || (mesh.primitives[0].extras && mesh.primitives[0].extras.targetNames) || [];
	const names = new Array(count).fill(null);
	if (vrm) {
		// Single-bind expressions first ("blink_l" before the two-bind "blink").
		const groups = vrm.blendShapeMaster.blendShapeGroups.filter((g) => g.binds && g.binds.length);
		groups.sort((a, b) => a.binds.length - b.binds.length);
		for (const g of groups) {
			for (const b of g.binds) {
				if (b.mesh === mi && names[b.index] === null) names[b.index] = (g.presetName === 'unknown' ? g.name : g.presetName).toLowerCase();
			}
		}
	} else {
		const taken = new Set();
		for (let i = 0; i < count; i++) {
			const full = String(old[i] || '');
			const short = full.replace(/^(blendshape\d*|[^.]*\b(face|body|head)[^.]*)\./i, '');
			const hit = EXPRESSIONS.find(([e, re]) => !taken.has(e) && (re.test(full) || re.test(short)));
			if (hit) {
				names[i] = hit[0];
				taken.add(hit[0]);
			}
		}
	}
	for (let i = 0; i < count; i++) if (names[i] === null) names[i] = String(old[i] || 'shape_' + i).replace(/^(blink|joy|fun|sorrow|angry|a|i|u|e|o)$/i, 'orig_$1');
	if (!vrm && !keepMorphs) {
		const known = new Set(EXPRESSIONS.map(([e]) => e));
		const keepIdx = names.map((n, i) => (known.has(n) ? i : -1)).filter((i) => i >= 0);
		if (keepIdx.length < names.length) {
			console.log('mesh ' + mi + ': dropping ' + (names.length - keepIdx.length) + ' morph target(s) that are no known expression');
			for (const p of mesh.primitives) {
				p.targets = keepIdx.map((i) => p.targets[i]);
				if (!p.targets.length) delete p.targets;
			}
			if (mesh.weights) mesh.weights = keepIdx.map((i) => mesh.weights[i]);
			if (mesh.weights && !mesh.weights.length) delete mesh.weights;
			names.splice(0, names.length, ...keepIdx.map((i) => names[i]));
		}
	}
	if (names.length) mesh.extras = { targetNames: names };
	else delete mesh.extras;
	for (const p of mesh.primitives) delete p.extras;
	console.log('mesh ' + mi + ' (' + (mesh.name || '') + ') expressions: ' + names.map((n, i) => (n === old[i] ? n : n + (old[i] ? '<-' + old[i] : ''))).join(', '));
}

if (!vrm) fixHierarchy();
const want = ['hips', 'spine', 'chest', 'neck', 'head', 'leftUpperArm', 'rightUpperArm', 'leftLowerArm', 'rightLowerArm',
	'leftHand', 'rightHand', 'leftUpperLeg', 'rightUpperLeg', 'leftLowerLeg', 'rightLowerLeg'];
console.log('humanoid: ' + Object.entries(humanoid).map(([k, v]) => k + '=' + v).join(' '));
const missing = want.filter((b) => !(b in humanoid));
if (missing.length) console.log('MISSING bones (poses need them; add --map bone=NodeName): ' + missing.join(', '));
if (!joints.size) console.log('NO SKELETON: this model is not rigged, so it can only be shown standing still.');
if (infoOnly) console.log('joints: ' + [...new Set((gltf.skins || []).flatMap((sk) => sk.joints))].map((i) => gltf.nodes[i].name).join(', '));
if (infoOnly) {
	const tris = (gltf.meshes || []).reduce((a, m) => a + m.primitives.reduce((b, p) => b + (p.indices !== undefined ? gltf.accessors[p.indices].count : gltf.accessors[p.attributes.POSITION].count) / 3, 0), 0);
	console.log('triangles: ' + tris + ', materials: ' + (gltf.materials || []).length + ', images: ' + (gltf.images || []).map((im) => imageMime(im) + ' ' + imageBytes(im).length).join(', '));
	console.log('animations: ' + (gltf.animations || []).map((a) => a.name).join(', '));
	process.exit(0);
}

// ---------------------------------------------------------------- dropping what the app doesn't use
for (const mesh of gltf.meshes || []) {
	for (const p of mesh.primitives) {
		for (const k of Object.keys(p.attributes)) if (/^TEXCOORD_[1-9]|^TANGENT$/.test(k)) delete p.attributes[k];
		for (const t of p.targets || []) {
			delete t.NORMAL;
			delete t.TANGENT;
		}
	}
}
delete gltf.animations;
const usedImages = new Map(); // old image index -> {alpha}
for (const m of gltf.materials || []) {
	delete m.normalTexture;
	delete m.occlusionTexture;
	delete m.emissiveTexture;
	if (m.extensions) {
		for (const k of Object.keys(m.extensions)) if (k !== 'KHR_materials_unlit' && k !== 'KHR_texture_transform') delete m.extensions[k];
	}
	const pbr = m.pbrMetallicRoughness || (m.pbrMetallicRoughness = {});
	delete pbr.metallicRoughnessTexture;
	pbr.metallicFactor = 0;
	pbr.roughnessFactor = 1;
	if (unlit) {
		m.extensions = m.extensions || {};
		m.extensions.KHR_materials_unlit = {};
	}
	if (m.extensions && !Object.keys(m.extensions).length) delete m.extensions;
	if (pbr.baseColorTexture) {
		const src = gltf.textures[pbr.baseColorTexture.index].source;
		const prev = usedImages.get(src) || { alpha: false };
		prev.alpha = prev.alpha || (m.alphaMode && m.alphaMode !== 'OPAQUE');
		usedImages.set(src, prev);
	}
}
if (vrm) delete gltf.extensions.VRM;
if (gltf.extensions && !Object.keys(gltf.extensions).length) delete gltf.extensions;
gltf.extensionsUsed = (gltf.extensionsUsed || []).filter((e) => e !== 'VRM' && !/^VRMC_/.test(e) && !/^KHR_materials_(?!unlit)/.test(e));
if (unlit && !gltf.extensionsUsed.includes('KHR_materials_unlit')) gltf.extensionsUsed.push('KHR_materials_unlit');
if (!gltf.extensionsUsed.length) delete gltf.extensionsUsed;
delete gltf.extensionsRequired;

const meta = (vrm && vrm.meta) || {};
gltf.asset.extras = Object.assign({}, gltf.asset.extras || {}, {
	title: meta.title || (gltf.asset.extras && gltf.asset.extras.title),
	license: licenseArg || meta.licenseName || (gltf.asset.extras && gltf.asset.extras.license),
	author: authorArg || meta.author || (gltf.asset.extras && gltf.asset.extras.author),
	source: source || meta.reference || (gltf.asset.extras && gltf.asset.extras.source),
	humanoid: humanoid,
});

// ---------------------------------------------------------------- textures
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'slim-avatar-'));
const resizer = path.join(__dirname, 'resize_image.ps1');
const newImageBytes = new Map();
for (const [src, info] of usedImages) {
	const img = gltf.images[src];
	const ext = imageMime(img) === 'image/jpeg' ? '.jpg' : '.png';
	const inFile = path.join(tmp, 'in' + src + ext);
	fs.writeFileSync(inFile, imageBytes(img));
	const outExt = info.alpha ? '.png' : '.jpg';
	const outFile = path.join(tmp, 'out' + src + outExt);
	let out;
	try {
		out = cp.execFileSync('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', resizer, '-in', inFile, '-out', outFile, '-max', String(maxTexture)], { encoding: 'utf8' });
	} catch (e) {
		throw new Error('resizing a texture failed (needs Windows PowerShell): ' + e.message);
	}
	console.log('texture ' + src + ': ' + out.trim());
	newImageBytes.set(src, { bytes: fs.readFileSync(outFile), mime: outExt === '.jpg' ? 'image/jpeg' : 'image/png', name: img.name });
}
fs.rmSync(tmp, { recursive: true, force: true });

// ---------------------------------------------------------------- one new binary buffer
const chunks = [];
let size = 0;
const newViews = [];
const addView = (bytes, extra) => {
	while (size % 4) {
		chunks.push(Buffer.alloc(1));
		size += 1;
	}
	newViews.push(Object.assign({ buffer: 0, byteOffset: size, byteLength: bytes.length }, extra || {}));
	chunks.push(bytes);
	size += bytes.length;
	return newViews.length - 1;
};
const viewMap = new Map();
const keepView = (i) => {
	if (!viewMap.has(i)) {
		const bv = gltf.bufferViews[i];
		const extra = {};
		if (bv.byteStride) extra.byteStride = bv.byteStride;
		if (bv.target) extra.target = bv.target;
		viewMap.set(i, addView(viewBytes(i), extra));
	}
	return viewMap.get(i);
};
const newAccessors = [];
const accMap = new Map();
const COMPONENTS = { SCALAR: 1, VEC2: 2, VEC3: 3, VEC4: 4, MAT4: 16 };
const keepAccessor = (i, sparse) => {
	if (accMap.has(i)) return accMap.get(i);
	const a = Object.assign({}, gltf.accessors[i]);
	if (overrides.has(i)) {
		const o = overrides.get(i);
		delete a.byteOffset;
		delete a.sparse;
		if (a.componentType !== 5126) {
			delete a.min;
			delete a.max;
		}
		a.componentType = o.componentType;
		a.count = o.count;
		if (o.normalized) a.normalized = true;
		else delete a.normalized;
		a.bufferView = addView(o.bytes, o.target ? { target: o.target } : {});
		newAccessors.push(a);
		accMap.set(i, newAccessors.length - 1);
		return newAccessors.length - 1;
	}
	if (sparse && a.componentType === 5126 && a.bufferView !== undefined && !a.sparse) {
		// A morph target: store only the vertices it moves.
		const n = COMPONENTS[a.type];
		const bytes = viewBytes(a.bufferView);
		const stride = gltf.bufferViews[a.bufferView].byteStride || n * 4;
		const indices = [];
		const values = [];
		for (let v = 0; v < a.count; v++) {
			const off = (a.byteOffset || 0) + v * stride;
			const vals = [];
			let moved = false;
			for (let c = 0; c < n; c++) {
				const x = bytes.readFloatLE(off + c * 4);
				vals.push(x);
				if (Math.abs(x) > 1e-7) moved = true;
			}
			if (moved) {
				indices.push(v);
				values.push(...vals);
			}
		}
		delete a.bufferView;
		delete a.byteOffset;
		if (indices.length) {
			const big = a.count > 65535;
			const ib = Buffer.alloc(indices.length * (big ? 4 : 2));
			indices.forEach((v, k) => (big ? ib.writeUInt32LE(v, k * 4) : ib.writeUInt16LE(v, k * 2)));
			const vb = Buffer.alloc(values.length * 4);
			values.forEach((x, k) => vb.writeFloatLE(x, k * 4));
			a.sparse = {
				count: indices.length,
				indices: { bufferView: addView(ib), componentType: big ? 5125 : 5123 },
				values: { bufferView: addView(vb) },
			};
		}
	} else {
		if (a.bufferView !== undefined && !a.sparse) {
			// Only this accessor's own bytes (views can be shared with dropped data).
			const bv = gltf.bufferViews[a.bufferView];
			const elem = NCOMP[a.type] * CSIZE[a.componentType];
			const stride = elem % 4 && a.type !== 'SCALAR' ? elem + 4 - (elem % 4) : elem;
			const src = buffers[bv.buffer || 0];
			const from = (bv.byteOffset || 0) + (a.byteOffset || 0);
			const srcStride = bv.byteStride || elem;
			const out = Buffer.alloc(a.count * stride);
			for (let v = 0; v < a.count; v++) src.copy(out, v * stride, from + v * srcStride, from + v * srcStride + elem);
			const extra = {};
			if (stride !== elem) extra.byteStride = stride;
			if (bv.target) extra.target = bv.target;
			a.bufferView = addView(out, extra);
			delete a.byteOffset;
		} else if (a.bufferView !== undefined) {
			a.bufferView = keepView(a.bufferView);
		}
		if (a.sparse) {
			a.sparse = JSON.parse(JSON.stringify(a.sparse));
			a.sparse.indices.bufferView = keepView(a.sparse.indices.bufferView);
			a.sparse.values.bufferView = keepView(a.sparse.values.bufferView);
		}
	}
	newAccessors.push(a);
	accMap.set(i, newAccessors.length - 1);
	return newAccessors.length - 1;
};
for (const mesh of gltf.meshes || []) {
	for (const p of mesh.primitives) {
		for (let k = 0; p.attributes['WEIGHTS_' + k] !== undefined; k++) {
			const acc = p.attributes['WEIGHTS_' + k];
			if (overrides.has(acc) || gltf.accessors[acc].componentType !== 5126) continue;
			const ws = readAccessor(acc);
			const q = [];
			for (let v = 0; v < ws.length; v += 4) {
				const row = ws.slice(v, v + 4).map((w) => Math.round(w * 255));
				const sum = row.reduce((a, b) => a + b, 0);
				if (sum > 0 && k === 0) row[row.indexOf(Math.max(...row))] += 255 - sum;
				q.push(...row);
			}
			overrides.set(acc, { bytes: pack(q, 5121), componentType: 5121, count: gltf.accessors[acc].count, normalized: true });
		}
		// 32-bit indices where 16 bits do.
		if (p.indices !== undefined && gltf.accessors[p.indices].componentType === 5125 && !overrides.has(p.indices)) {
			const idx = readAccessor(p.indices);
			if (idx.reduce((a, b) => Math.max(a, b), 0) < 65536) overrides.set(p.indices, { bytes: pack(idx, 5123), componentType: 5123, count: idx.length, target: 34963 });
		}
		for (const k of Object.keys(p.attributes)) p.attributes[k] = keepAccessor(p.attributes[k]);
		if (p.indices !== undefined) p.indices = keepAccessor(p.indices);
		for (const t of p.targets || []) for (const k of Object.keys(t)) t[k] = keepAccessor(t[k], true);
	}
}
for (const skin of gltf.skins || []) {
	if (skin.inverseBindMatrices !== undefined) skin.inverseBindMatrices = keepAccessor(skin.inverseBindMatrices);
}
for (const node of gltf.nodes || []) {
	if (node.extras && node.extras.targetNames) delete node.extras.targetNames;
}

// Only the colour textures stay.
const imageMap = new Map();
const newImages = [];
for (const [src, im] of newImageBytes) {
	imageMap.set(src, newImages.length);
	newImages.push({ name: im.name, mimeType: im.mime, bufferView: addView(im.bytes) });
}
const newTextures = [];
const textureMap = new Map();
const newSamplers = [];
const samplerMap = new Map();
for (const m of gltf.materials || []) {
	const ref = m.pbrMetallicRoughness.baseColorTexture;
	if (!ref) continue;
	const old = ref.index;
	if (!textureMap.has(old)) {
		const t = gltf.textures[old];
		const nt = { source: imageMap.get(t.source) };
		if (t.sampler !== undefined) {
			if (!samplerMap.has(t.sampler)) {
				samplerMap.set(t.sampler, newSamplers.length);
				newSamplers.push(gltf.samplers[t.sampler]);
			}
			nt.sampler = samplerMap.get(t.sampler);
		}
		textureMap.set(old, newTextures.length);
		newTextures.push(nt);
	}
	ref.index = textureMap.get(old);
}
gltf.images = newImages;
gltf.textures = newTextures;
gltf.samplers = newSamplers;
for (const k of ['images', 'textures', 'samplers']) if (!gltf[k].length) delete gltf[k];

gltf.accessors = newAccessors;
gltf.bufferViews = newViews;
while (size % 4) {
	chunks.push(Buffer.alloc(1));
	size += 1;
}
gltf.buffers = [{ byteLength: size }];

// ---------------------------------------------------------------- writing the .glb
let json = Buffer.from(JSON.stringify(gltf), 'utf8');
if (json.length % 4) json = Buffer.concat([json, Buffer.alloc(4 - (json.length % 4), 0x20)]);
const newBin = Buffer.concat(chunks);
const header = Buffer.alloc(12);
header.writeUInt32LE(0x46546c67, 0);
header.writeUInt32LE(2, 4);
header.writeUInt32LE(12 + 8 + json.length + 8 + newBin.length, 8);
const jsonHead = Buffer.alloc(8);
jsonHead.writeUInt32LE(json.length, 0);
jsonHead.writeUInt32LE(0x4e4f534a, 4);
const binHead = Buffer.alloc(8);
binHead.writeUInt32LE(newBin.length, 0);
binHead.writeUInt32LE(0x004e4942, 4);
fs.writeFileSync(outPath, Buffer.concat([header, jsonHead, json, binHead, newBin]));
console.log(inPath + ' -> ' + outPath + ' (' + header.readUInt32LE(8) + ' bytes)');
