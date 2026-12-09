/*
	A SCOPE READER FOR LUAU, FOR THE TWO MISTAKES THE OTHER GATES CANNOT SEE.

	Both of these parse, both of these load, and both were in `main` with every
	gate green:

	  1. A local read ABOVE its own `local` statement.

	         local self = { _rows = slotRows }     -- line 318
	         local slotRows = {}                   -- line 325

	     A local does not exist before its statement, so line 318 reads a GLOBAL
	     called `slotRows`. That is nil. Nothing complains until the first
	     method that walks the table.

	  2. A member of a module that the module does not have.

	         UiTheme.color(UiTheme.Palette.Slab)   -- the key was renamed

	     Indexing a table with a name it lacks is nil, not an error, so the
	     failure is wherever the nil is finally used -- here, at require time,
	     which took the whole client bootstrap with it.

	`loadstring` is a parser: it answers "is this Luau", and both of the above
	are. The regex checks in check_project_structure.mjs cannot tell a value
	from a type annotation or a field name from a variable, so they cannot ask
	"is this name declared HERE" at all. That question needs scopes, and scopes
	need a parser. This is one: a recursive descent over the Luau grammar that
	keeps nothing but the names in scope.

	WHAT IT RETURNS

	  analyze(source) -> {
	    undeclared: [{ name, line, declaredLaterAt }],
	    members:    [{ base, path: [string], line }],
	  }

	`undeclared` is every identifier in VALUE position that is neither a local in
	scope nor a known engine/library global. `declaredLaterAt` is the line of a
	later `local` of the same name, when there is one -- that is case 1, and the
	message can say so.

	`members` is every `Name.a.b` chain in value position whose base is a local
	declared at the top level of the file -- which is what a required module is.
	The caller decides which bases are modules it can check.

	WHAT IT DELIBERATELY DOES NOT DO

	It does not type-check, and it does not evaluate. Type annotations are
	parsed only far enough to be skipped, because a name in a type is not a
	read. `typeof(expr)` is the one exception: its argument is a value.

	IF THIS FILE THROWS ON VALID LUAU

	Then the grammar below is missing a construct, and the fix is here, not in
	the source being checked. The error names the line and the token.

	HOW IT WAS CHECKED

	Against the real analyzer (luau-analyze 0.749, built from source; it is
	not a dependency of this repository). On the 70 files of src/ both report
	nothing. Then every `local`, `local function` and `for` declaration in
	src/ was renamed in a copy of its file, one at a time -- 1906 copies, each
	leaving the old name undeclared at its uses -- and both tools were run on
	each copy. This file parsed all 1906, and reported every name on every
	line the analyzer did. In 4 copies it reported a name the analyzer did
	not: a variable that is ASSIGNED before it is read (`scheduled = true`). The
	analyzer lets an assignment create a global. This file does not, because
	no file in this project has a reason to create one.

	That is evidence about the grammar this project uses today, not a proof
	about Luau. A construct no file here uses has not been exercised.
*/

const KEYWORDS = new Set([
	"and", "break", "do", "else", "elseif", "end", "false", "for", "function",
	"if", "in", "local", "nil", "not", "or", "repeat", "return", "then", "true",
	"until", "while",
]);

// Longest first: `..=` before `..`, `//=` before `//`.
const SYMBOLS = [
	"...", "..=", "//=", "::", "->", "==", "~=", "<=", ">=", "+=", "-=", "*=",
	"/=", "%=", "^=", "..", "//",
];

const BINARY = new Set([
	"+", "-", "*", "/", "//", "%", "^", "..", "==", "~=", "<", "<=", ">", ">=",
	"and", "or",
]);

const COMPOUND = new Set(["+=", "-=", "*=", "/=", "//=", "%=", "^=", "..="]);

/*
	THE NAMES THAT EXIST WITHOUT BEING DECLARED.

	The Luau library, then what Roblox adds. A name missing from this list is
	reported, so a new engine global needs one line here -- which is the right
	cost: the alternative is a list so open that a typo passes.
*/
export const KNOWN_GLOBALS = new Set([
	// Luau
	"assert", "error", "getfenv", "getmetatable", "ipairs", "next", "newproxy",
	"pairs", "pcall", "print", "rawequal", "rawget", "rawlen", "rawset",
	"require", "select", "setfenv", "setmetatable", "tonumber", "tostring",
	"type", "typeof", "unpack", "xpcall", "gcinfo", "_G", "_VERSION",
	"bit32", "buffer", "coroutine", "debug", "math", "os", "string", "table",
	"utf8", "vector",
	// Roblox
	"game", "workspace", "script", "shared", "plugin", "task", "tick", "time",
	"wait", "spawn", "delay", "warn", "elapsedTime", "settings", "UserSettings",
	"Enum", "Instance", "Axes", "BrickColor", "CFrame", "CatalogSearchParams",
	"Color3", "ColorSequence", "ColorSequenceKeypoint", "Content", "DateTime",
	"DockWidgetPluginGuiInfo", "Faces", "FloatCurveKey", "Font", "NumberRange",
	"NumberSequence", "NumberSequenceKeypoint", "OverlapParams", "PathWaypoint",
	"PhysicalProperties", "Random", "Ray", "RaycastParams", "Rect", "Region3",
	"Region3int16", "RotationCurveKey", "Secret", "SharedTable", "TweenInfo",
	"UDim", "UDim2", "Vector2", "Vector2int16", "Vector3", "Vector3int16",
]);

function longBracketLevel(src, at) {
	// `[` `=`* `[` at `at`: returns the number of `=`, or -1.
	if (src[at] !== "[") return -1;
	let i = at + 1;
	while (src[i] === "=") i += 1;
	return src[i] === "[" ? i - at - 1 : -1;
}

export function tokenize(src) {
	const tokens = [];
	let i = 0;
	let line = 1;
	const push = (t, v) => tokens.push({ t, v, line });

	const skipLong = (level) => {
		// `i` is on the opening `[`. Leaves `i` after the closing bracket.
		const close = "]" + "=".repeat(level) + "]";
		const end = src.indexOf(close, i + level + 2);
		const stop = end === -1 ? src.length : end + close.length;
		for (let k = i; k < stop; k += 1) if (src[k] === "\n") line += 1;
		i = stop;
	};

	// Reads tokens until the source ends, or -- inside `{...}` of an
	// interpolated string -- until the brace that closes it.
	const run = (insideInterpolation) => {
		let depth = 0;
		while (i < src.length) {
			const c = src[i];
			if (c === "\n") {
				line += 1;
				i += 1;
				continue;
			}
			if (c === " " || c === "\t" || c === "\r") {
				i += 1;
				continue;
			}
			if (c === "-" && src[i + 1] === "-") {
				const level = longBracketLevel(src, i + 2);
				if (level >= 0) {
					i += 2;
					skipLong(level);
				} else {
					while (i < src.length && src[i] !== "\n") i += 1;
				}
				continue;
			}
			if (c === "[") {
				const level = longBracketLevel(src, i);
				if (level >= 0) {
					push("str", "");
					skipLong(level);
					continue;
				}
			}
			if (c === '"' || c === "'") {
				push("str", "");
				const quoted = tokens[tokens.length - 1];
				const start = i + 1;
				i += 1;
				while (i < src.length && src[i] !== c) {
					if (src[i] === "\\") i += 1;
					if (src[i] === "\n") line += 1;
					i += 1;
				}
				// The raw text between the quotes, for callers that look for
				// a literal class name in `Instance.new("Frame")`. It is kept
				// out of `v` so that a string holding "(" is never taken for
				// the symbol.
				quoted.text = src.slice(start, i);
				i += 1;
				continue;
			}
			if (c === "`") {
				/*
					AN INTERPOLATED STRING HOLDS EXPRESSIONS, AND THEY ARE READS.

					`{name}` inside backticks is code. It is emitted as
					`"" .. (name)` so the parser sees an ordinary expression and
					resolves the names in it like any other.
				*/
				push("str", "");
				i += 1;
				while (i < src.length && src[i] !== "`") {
					if (src[i] === "\\") {
						i += 2;
						continue;
					}
					if (src[i] === "{") {
						i += 1;
						push("sym", "..");
						push("sym", "(");
						run(true);
						push("sym", ")");
						continue;
					}
					if (src[i] === "\n") line += 1;
					i += 1;
				}
				i += 1;
				continue;
			}
			if (/[0-9]/.test(c) || (c === "." && /[0-9]/.test(src[i + 1] ?? ""))) {
				const m = /^(0[xX][0-9a-fA-F_]+|0[bB][01_]+|[0-9][0-9_]*(\.[0-9_]*)?([eE][+-]?[0-9_]+)?|\.[0-9][0-9_]*([eE][+-]?[0-9_]+)?)/.exec(
					src.slice(i, i + 64),
				);
				push("num", m[0]);
				i += m[0].length;
				continue;
			}
			if (/[A-Za-z_]/.test(c)) {
				let j = i + 1;
				while (j < src.length && /[A-Za-z0-9_]/.test(src[j])) j += 1;
				const word = src.slice(i, j);
				push(KEYWORDS.has(word) ? "kw" : "name", word);
				i = j;
				continue;
			}
			if (insideInterpolation) {
				if (c === "{") depth += 1;
				if (c === "}") {
					if (depth === 0) {
						i += 1;
						return;
					}
					depth -= 1;
				}
			}
			const symbol = SYMBOLS.find((s) => src.startsWith(s, i)) ?? c;
			push("sym", symbol);
			i += symbol.length;
		}
	};

	run(false);
	tokens.push({ t: "eof", v: "<end of file>", line });
	return tokens;
}

class Parser {
	constructor(tokens) {
		this.tokens = tokens;
		this.i = 0;
		// Each scope: name -> { line, top }. `top` marks the file's own scope.
		this.scopes = [new Map()];
		this.undeclared = [];
		this.members = [];
		this.localLines = new Map(); // name -> [lines of every `local name`]
	}

	// --- tokens -----------------------------------------------------------

	peek(offset = 0) {
		return this.tokens[Math.min(this.i + offset, this.tokens.length - 1)];
	}
	next() {
		const token = this.peek();
		this.i += 1;
		return token;
	}
	is(value, offset = 0) {
		const token = this.peek(offset);
		return (token.t === "sym" || token.t === "kw") && token.v === value;
	}
	isName(value, offset = 0) {
		const token = this.peek(offset);
		return token.t === "name" && (value === undefined || token.v === value);
	}
	accept(value) {
		if (this.is(value)) {
			this.i += 1;
			return true;
		}
		return false;
	}
	expect(value) {
		if (!this.accept(value)) this.fail(`expected '${value}'`);
	}
	expectName() {
		if (!this.isName()) this.fail("expected a name");
		return this.next();
	}
	fail(what) {
		const token = this.peek();
		throw new Error(`line ${token.line}: ${what}, found '${token.v}'`);
	}

	// --- scopes -----------------------------------------------------------

	push() {
		this.scopes.push(new Map());
	}
	pop() {
		this.scopes.pop();
	}
	declare(token) {
		this.scopes[this.scopes.length - 1].set(token.v, {
			line: token.line,
			top: this.scopes.length === 1,
		});
		if (!this.localLines.has(token.v)) this.localLines.set(token.v, []);
		this.localLines.get(token.v).push(token.line);
	}
	lookup(name) {
		for (let k = this.scopes.length - 1; k >= 0; k -= 1) {
			const entry = this.scopes[k].get(name);
			if (entry) return entry;
		}
		return null;
	}
	use(token) {
		const entry = this.lookup(token.v);
		if (!entry && !KNOWN_GLOBALS.has(token.v)) {
			this.undeclared.push({ name: token.v, line: token.line });
		}
		return entry;
	}

	// --- statements -------------------------------------------------------

	atBlockEnd() {
		const token = this.peek();
		return (
			token.t === "eof" ||
			(token.t === "kw" && (token.v === "end" || token.v === "else" || token.v === "elseif" || token.v === "until"))
		);
	}

	block() {
		while (!this.atBlockEnd()) {
			if (this.accept("return")) {
				if (!this.atBlockEnd() && !this.is(";")) this.expressionList();
				this.accept(";");
				break;
			}
			this.statement();
			this.accept(";");
		}
	}

	scopedBlock() {
		this.push();
		this.block();
		this.pop();
	}

	attributes() {
		while (this.accept("@")) {
			if (this.accept("[")) {
				let depth = 1;
				while (depth > 0 && this.peek().t !== "eof") {
					if (this.is("[")) depth += 1;
					if (this.is("]")) depth -= 1;
					this.next();
				}
			} else {
				this.expectName();
			}
		}
	}

	statement() {
		this.attributes();

		if (this.accept("do")) {
			this.scopedBlock();
			this.expect("end");
			return;
		}
		if (this.accept("while")) {
			this.expression();
			this.expect("do");
			this.scopedBlock();
			this.expect("end");
			return;
		}
		if (this.accept("repeat")) {
			// `until` can see the locals of the body, so the scope closes after it.
			this.push();
			this.block();
			this.expect("until");
			this.expression();
			this.pop();
			return;
		}
		if (this.accept("if")) {
			this.expression();
			this.expect("then");
			this.scopedBlock();
			while (this.accept("elseif")) {
				this.expression();
				this.expect("then");
				this.scopedBlock();
			}
			if (this.accept("else")) this.scopedBlock();
			this.expect("end");
			return;
		}
		if (this.accept("for")) {
			const names = this.bindingList();
			if (this.accept("=")) {
				this.expression();
				this.expect(",");
				this.expression();
				if (this.accept(",")) this.expression();
			} else {
				this.expect("in");
				this.expressionList();
			}
			this.expect("do");
			this.push();
			for (const name of names) this.declare(name);
			this.block();
			this.pop();
			this.expect("end");
			return;
		}
		if (this.accept("function")) {
			// `function a.b.c:d()` -- `a` is a read; the rest are field names.
			this.use(this.expectName());
			let method = false;
			while (this.accept(".")) this.expectName();
			if (this.accept(":")) {
				this.expectName();
				method = true;
			}
			this.functionBody(method);
			return;
		}
		if (this.accept("local")) {
			if (this.accept("function")) {
				// Declared BEFORE its body, so it can call itself.
				this.declare(this.expectName());
				this.functionBody(false);
				return;
			}
			const names = this.bindingList();
			if (this.accept("=")) this.expressionList();
			// ...and these AFTER the right-hand side: `local x = x` reads the outer x.
			for (const name of names) this.declare(name);
			return;
		}
		if (this.accept("break")) return;

		// `continue`, `type` and `export` are names that act as keywords only
		// at the start of a statement, and only when what follows fits.
		if (this.isName("continue") && !this.continuesAsExpression(1)) {
			this.next();
			return;
		}
		if (this.isName("export") && this.isName("type", 1)) this.next();
		if (this.isName("type") && (this.isName(undefined, 1) || this.is("function", 1))) {
			this.next();
			if (this.accept("function")) {
				this.expectName();
				this.functionBody(false);
				return;
			}
			this.expectName();
			if (this.is("<")) this.skipAngles();
			this.expect("=");
			this.type();
			return;
		}

		// An assignment or a call.
		this.primaryExpression();
		if (this.is("=") || this.is(",")) {
			while (this.accept(",")) this.primaryExpression();
			this.expect("=");
			this.expressionList();
			return;
		}
		const token = this.peek();
		if (token.t === "sym" && COMPOUND.has(token.v)) {
			this.next();
			this.expression();
		}
	}

	continuesAsExpression(offset) {
		const token = this.peek(offset);
		if (token.t === "str") return true;
		if (token.t !== "sym") return false;
		return ["=", ".", "[", "(", ":", ",", "{"].includes(token.v) || COMPOUND.has(token.v);
	}

	bindingList() {
		const names = [];
		do {
			names.push(this.expectName());
			if (this.accept(":")) this.type();
		} while (this.accept(","));
		return names;
	}

	functionBody(method) {
		this.push();
		if (method) this.declare({ v: "self", line: this.peek().line });
		if (this.is("<")) this.skipAngles();
		this.expect("(");
		while (!this.is(")")) {
			if (this.accept("...")) {
				if (this.accept(":")) this.type();
			} else {
				this.declare(this.expectName());
				if (this.accept(":")) this.type();
			}
			if (!this.accept(",")) break;
		}
		this.expect(")");
		if (this.accept(":")) this.type();
		this.block();
		this.expect("end");
		this.pop();
	}

	// --- expressions ------------------------------------------------------

	expressionList() {
		do {
			this.expression();
		} while (this.accept(","));
	}

	expression() {
		for (;;) {
			while (this.is("not") || this.is("-") || this.is("#")) this.next();
			this.simpleExpression();
			while (this.accept("::")) this.type();
			const token = this.peek();
			if ((token.t === "sym" || token.t === "kw") && BINARY.has(token.v)) {
				this.next();
				continue;
			}
			return;
		}
	}

	simpleExpression() {
		const token = this.peek();
		if (token.t === "num") {
			this.next();
			return;
		}
		if (token.t === "str") {
			this.next();
			return;
		}
		if (this.accept("nil") || this.accept("true") || this.accept("false") || this.accept("...")) return;
		if (this.is("{")) {
			this.table();
			return;
		}
		if (this.is("@")) this.attributes();
		if (this.accept("function")) {
			this.functionBody(false);
			return;
		}
		if (this.accept("if")) {
			// The if-EXPRESSION: no `end`, and `else` is mandatory.
			this.expression();
			this.expect("then");
			this.expression();
			while (this.accept("elseif")) {
				this.expression();
				this.expect("then");
				this.expression();
			}
			this.expect("else");
			this.expression();
			return;
		}
		this.primaryExpression();
	}

	primaryExpression() {
		let chain = null;
		if (this.isName()) {
			const token = this.next();
			const entry = this.use(token);
			// A member chain is recorded when its base is a top-level local,
			// which is the shape of `local X = require(...)`.
			if (entry && entry.top) chain = { base: token.v, path: [], line: token.line };
		} else if (this.accept("(")) {
			this.expression();
			this.expect(")");
		} else {
			this.fail("expected an expression");
		}

		for (;;) {
			if (this.accept(".")) {
				const field = this.expectName();
				if (chain) chain.path.push(field.v);
				continue;
			}
			// Anything but a plain `.name` ends the part of the chain that can
			// be checked by name: an index, a call, a method.
			if (chain && chain.path.length > 0) this.members.push(chain);
			chain = null;
			if (this.accept("[")) {
				this.expression();
				this.expect("]");
				continue;
			}
			if (this.accept(":")) {
				this.expectName();
				this.callArguments();
				continue;
			}
			if (this.is("(") || this.is("{") || this.peek().t === "str") {
				this.callArguments();
				continue;
			}
			return;
		}
	}

	callArguments() {
		if (this.accept("(")) {
			if (!this.is(")")) this.expressionList();
			this.expect(")");
			return;
		}
		if (this.is("{")) {
			this.table();
			return;
		}
		if (this.peek().t === "str") {
			this.next();
			return;
		}
		this.fail("expected call arguments");
	}

	table() {
		this.expect("{");
		while (!this.is("}")) {
			if (this.accept("[")) {
				this.expression();
				this.expect("]");
				this.expect("=");
				this.expression();
			} else if (this.isName() && this.is("=", 1)) {
				// `{ name = value }`: `name` is a key, not a read.
				this.next();
				this.next();
				this.expression();
			} else {
				this.expression();
			}
			if (!this.accept(",") && !this.accept(";")) break;
		}
		this.expect("}");
	}

	// --- types: parsed only to find where they end --------------------------

	skipBalanced(open, close) {
		this.expect(open);
		let depth = 1;
		while (depth > 0) {
			const token = this.next();
			if (token.t === "eof") this.fail(`unclosed '${open}' in a type`);
			if (token.t === "sym" && token.v === open) depth += 1;
			if (token.t === "sym" && token.v === close) depth -= 1;
		}
	}

	skipAngles() {
		this.skipBalanced("<", ">");
	}

	type() {
		if (!this.accept("|")) this.accept("&");
		for (;;) {
			this.simpleType();
			while (this.accept("?")) {
				// optional, possibly repeated
			}
			if (this.accept("|") || this.accept("&")) continue;
			return;
		}
	}

	simpleType() {
		const token = this.peek();
		if (token.t === "str") {
			this.next();
			return;
		}
		if (this.accept("nil") || this.accept("true") || this.accept("false")) return;
		if (this.is("{")) {
			this.skipBalanced("{", "}");
			return;
		}
		if (this.is("<")) {
			// A generic function type: <T>(T) -> T
			this.skipAngles();
			this.skipBalanced("(", ")");
			this.expect("->");
			this.type();
			return;
		}
		if (this.is("(")) {
			// Either a parenthesised type or a function type's parameters.
			this.skipBalanced("(", ")");
			if (this.accept("->")) this.type();
			return;
		}
		if (this.accept("...")) {
			this.simpleType();
			return;
		}
		if (this.isName()) {
			if (this.isName("typeof") && this.is("(", 1)) {
				// The one place a type holds a value.
				this.next();
				this.expect("(");
				this.expression();
				this.expect(")");
				return;
			}
			this.next();
			while (this.accept(".")) this.expectName();
			if (this.is("<")) this.skipAngles();
			this.accept("...");
			return;
		}
		this.fail("expected a type");
	}
}

export function analyze(source) {
	const parser = new Parser(tokenize(source));
	parser.block();
	if (parser.peek().t !== "eof") parser.fail("expected the end of the file");
	const undeclared = parser.undeclared.map((entry) => {
		const later = (parser.localLines.get(entry.name) ?? []).find((line) => line >= entry.line);
		return { ...entry, declaredLaterAt: later ?? null };
	});
	return { undeclared, members: parser.members };
}

export function describeUndeclared(entry) {
	if (entry.declaredLaterAt !== null) {
		return `'${entry.name}' is read on line ${entry.line} but its \`local\` is on line ${entry.declaredLaterAt}: a local does not exist above its own statement, so this reads a nil global`;
	}
	return `'${entry.name}' on line ${entry.line} is not a local in scope and not a known global`;
}
