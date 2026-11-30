// Pre-compresses web build files for Caddy's `precompressed br gzip`:
//   node tools/compress.js <file> [<file> ...]   ->  <file>.br and <file>.gz
// (Used by run.ps1 when Node.js is installed; otherwise it writes .gz itself.)
const fs = require('fs');
const zlib = require('zlib');

for (const file of process.argv.slice(2)) {
	const data = fs.readFileSync(file);
	fs.writeFileSync(file + '.gz', zlib.gzipSync(data, { level: 9 }));
	fs.writeFileSync(file + '.br', zlib.brotliCompressSync(data, {
		params: {
			[zlib.constants.BROTLI_PARAM_QUALITY]: 11,
			[zlib.constants.BROTLI_PARAM_SIZE_HINT]: data.length,
		},
	}));
}
