// Port of rune-psychoscript/src/transform. The parser is held in a separate
// context. Neither the AST nor the input is evaluated in the compiler.
(function (parse) {
  "use strict";

  const quoted = s => JSON.stringify(s).replace(/\u2028/g, "\\u2028").replace(/\u2029/g, "\\u2029");
  const access = s => "[" + quoted(s) + "]";
  const name = id => id.name ?? id.value;
  const member = (target, key) => key === "default"
    ? "(" + target + " && " + target + ".__esModule ? " + target + ".default : " + target + ")"
    : target + access(key);
  const esm = "exports.__esModule = true; ";
  const pureTypes = new Set(["TSDeclareFunction", "TSDeclareMethod", "TSIndexSignature",
    "TSInterfaceDeclaration", "TSTypeAliasDeclaration", "TSNamespaceExportDeclaration"]);
  const erase = new Set(["TSTypeAnnotation", "TSTypeParameterDeclaration",
    "TSTypeParameterInstantiation", "TSExpressionWithTypeArguments"]);
  const statements = new Set(["ExpressionStatement", "VariableDeclaration", "ThrowStatement", "ReturnStatement"]);
  const modifiers = new Set(["public", "protected", "private", "readonly", "abstract", "override", "declare"]);
  const metadata = new Set(["loc", "start", "end", "type", "extra", "leadingComments",
    "trailingComments", "innerComments", "comments", "tokens", "errors"]);
  const elided = n => n.declare || pureTypes.has(n.type) ||
    n.type === "TSImportEqualsDeclaration" && n.importKind === "type";
  const nl = s => (s.match(/\n/g) || []).length;
  const padding = n => "\n".repeat(Math.max(0, n));
  const fit = (n, s) => s + padding(n.loc.end.line - n.loc.start.line - nl(s));

  function bindings(n, result) {
    if (!n) return;
    switch (n.type) {
      case "Identifier": result.push(n.name); break;
      case "VariableDeclaration": for (const d of n.declarations) bindings(d.id, result); break;
      case "FunctionDeclaration": case "ClassDeclaration": bindings(n.id, result); break;
      case "ArrayPattern": for (const item of n.elements) bindings(item, result); break;
      case "ObjectPattern": for (const prop of n.properties) bindings(prop.value ?? prop.argument, result); break;
      case "RestElement": bindings(n.argument, result); break;
      case "AssignmentPattern": bindings(n.left, result); break;
    }
  }

  function cleanText(text) {
    return text.replace(/\t/g, " ").split(/\r\n?|\n/).map((line, i, lines) => {
      if (i > 0) line = line.replace(/^ +/, "");
      if (i + 1 < lines.length) line = line.replace(/ +$/, "");
      return line;
    }).filter(Boolean).join(" ");
  }

  return function transform(path, source) {
    const ts = /\.tsx?$/.test(path), jsx = /\.[jt]sx$/.test(path);
    const plugins = ["decoratorAutoAccessors"];
    if (ts) plugins.push("typescript");
    if (jsx) plugins.push("jsx");
    let ast;
    const error = (where, text) => new SyntaxError(path + ":" + where.line + ":" + (where.column + 1) + ": " + text);
    try {
      ast = parse(source, {sourceType: "unambiguous", plugins, tokens: true,
        allowReturnOutsideFunction: true, createParenthesizedExpressions: true,
        allowUndeclaredExports: true, attachComment: false});
    } catch (e) {
      if (e.loc) throw error(e.loc, e.message.replace(/\s+\(\d+:\d+\)$/, ""));
      throw e;
    }
    let hasESM = false, index = 0;
    const {tokens} = ast;
    const slice = n => source.slice(n.start, n.end);
    const temp = () => {
      let key;
      do { key = "__m" + index++; } while (source.includes(key));
      return key;
    };
    function reject(n, message) {
      throw error(n.loc.start, message + " (only erasable TypeScript syntax is supported)");
    }
    function tokenAt(start) {
      let a = 0, b = tokens.length;
      while (a < b) {
        const mid = (a + b) >>> 1;
        if (tokens[mid].start < start) a = mid + 1; else b = mid;
      }
      return a;
    }
    function firstToken(start, end, test) {
      for (let i = tokenAt(start); i < tokens.length && tokens[i].start < end; i++) {
        if (test(slice(tokens[i]))) return tokens[i];
      }
    }
    function lowerImport(n) {
      hasESM = true;
      if (n.importKind === "type") return ";";
      const load = "require(" + quoted(n.source.value) + ")";
      if (!n.specifiers.length) return load + ";";
      const specs = n.specifiers.filter(s => s.importKind !== "type");
      if (!specs.length) return ";";
      if (specs.length === 1 && specs[0].type === "ImportNamespaceSpecifier")
        return "const " + specs[0].local.name + " = " + load + ";";
      const module = temp();
      let code = "const " + module + " = " + load;
      for (const spec of specs) {
        const rhs = spec.type === "ImportNamespaceSpecifier" ? module :
          member(module, spec.imported ? name(spec.imported) : "default");
        code += ", " + spec.local.name + " = " + rhs;
      }
      return code + ";";
    }
    function lowerExport(n) {
      hasESM = true;
      if (n.exportKind === "type") return ";";
      const decl = n.declaration;
      if (decl) {
        if (elided(decl)) return ";";
        const code = padding(decl.loc.start.line - n.loc.start.line) + lower(decl);
        if (n.type === "ExportDefaultDeclaration") {
          if ((decl.type === "FunctionDeclaration" || decl.type === "ClassDeclaration") && decl.id)
            return code + "; " + esm + "exports.default = " + decl.id.name + ";";
          return esm + "exports.default = " + code + ";";
        }
        const names = [];
        bindings(decl, names);
        return code + "; " + esm + names.map(k => "exports" + access(k) + " = " + k + ";").join(" ");
      }
      const module = n.source && temp();
      const load = module && "require(" + quoted(n.source.value) + ")";
      const prefix = module ? "const " + module + " = " + load + "; " + esm : esm;
      if (n.type === "ExportAllDeclaration") {
        return prefix + "if (" + module + " && (typeof " + module + " === 'object' || typeof " +
          module + " === 'function')) { for (const __k of Object.keys(" + module +
          ")) { if (__k !== 'default' && __k !== '__esModule') exports[__k] = " + module + "[__k]; } }";
      }
      const specs = n.specifiers.filter(s => s.exportKind !== "type");
      if (!specs.length) return module && !n.specifiers.length ? load + ";" : ";";
      let result = prefix;
      for (const spec of specs) {
        const rhs = spec.type === "ExportNamespaceSpecifier" ? module :
          module ? member(module, name(spec.local)) : name(spec.local);
        result += "exports" + access(name(spec.exported)) + " = " + rhs + "; ";
      }
      return result;
    }

    function element(n) {
      let line = n.loc.start.line;
      let out = "__rune_jsx(";
      function sync(pos) { out += padding(pos - line); line = Math.max(line, pos); }
      function expression(node) {
        sync(node.loc.start.line);
        const code = lower(node);
        out += node.type === "SequenceExpression" ? "(" + code + ")" : code;
        line += nl(code);
      }
      function attribute(attr) {
        sync(attr.loc.start.line);
        if (attr.type === "JSXSpreadAttribute") {
          out += "...";
          expression(attr.argument);
          return;
        }
        const key = slice(attr.name);
        out += (key === "__proto__" ? access(key) : quoted(key)) + ": ";
        const value = attr.value;
        if (!value) { out += "true"; return; }
        if (value.type === "StringLiteral") out += quoted(value.value);
        else if (value.type === "JSXExpressionContainer") {
          if (value.expression.type === "JSXEmptyExpression") out += "undefined";
          else expression(value.expression);
        } else expression(value);
      }
      if (n.type === "JSXFragment") out += "__rune_frag, null";
      else {
        const {name, attributes} = n.openingElement;
        const tag = slice(name);
        const intrinsic = name.type === "JSXNamespacedName" ||
          (name.type === "JSXIdentifier" && tag !== "this" && (/^[a-z]/.test(tag) || tag.includes("-")));
        out += (intrinsic ? quoted(tag) : tag) + ", ";
        if (!attributes.length) out += "null";
        else {
          out += "{ ";
          attributes.forEach((item, i) => { if (i) out += ", "; attribute(item); });
          out += " }";
        }
      }
      for (const child of n.children) {
        if (child.type === "JSXText") {
          const text = cleanText(child.value);
          if (text) {
            out += ", ";
            sync(child.loc.start.line + nl((slice(child).match(/^[ \t\r\n]*/) || [""])[0]));
            out += quoted(text);
          }
        } else if (child.type === "JSXExpressionContainer") {
          if (child.expression.type === "JSXEmptyExpression") continue;
          out += ", ";
          expression(child.expression);
        } else if (child.type === "JSXSpreadChild") {
          out += ", ...";
          expression(child.expression);
        } else {
          out += ", ";
          expression(child);
        }
      }
      sync(n.loc.end.line);
      const separate = n.start > 0 && /[$\w\u0080-\uffff]/.test(source[n.start - 1]);
      return (separate ? " " : "") + out + ")";
    }

    // Each subtree rewrites only its direct children. Keeping intervening
    // source text retains whitespace, comments and statement boundaries.
    function lower(n, parent) {
      if (elided(n)) return fit(n, ";");
      if (erase.has(n.type)) return fit(n, " ");
      switch (n.type) {
        case "TSEnumDeclaration": reject(n, "TypeScript enum requires runtime code generation");
        case "TSModuleDeclaration": reject(n, "TypeScript namespace/module requires runtime code generation");
        case "TSImportEqualsDeclaration": reject(n, "TypeScript import = is unsupported");
        case "TSExportAssignment": reject(n, "Use export default or module.exports instead of export =");
        case "TSParameterProperty": reject(n, "TypeScript constructor parameter properties require runtime code generation");
        case "TSTypeAssertion": reject(n, "Use as T instead of angle-bracket assertions");
        case "TSAsExpression": case "TSSatisfiesExpression": case "TSNonNullExpression":
        case "TSInstantiationExpression": return fit(n, lower(n.expression, n) + " ");
        case "ImportDeclaration": return fit(n, lowerImport(n));
        case "ExportNamedDeclaration": case "ExportDefaultDeclaration":
        case "ExportAllDeclaration": return fit(n, lowerExport(n));
        case "JSXElement": case "JSXFragment": return element(n);
      }
      const edits = [];
      const remove = (start, end) => {
        if (end > start) edits.push({start, end, text: " " + padding(nl(source.slice(start, end)))});
      };
      const drop = t => { if (t) remove(t.start, t.end); };
      if (n.type === "ClassDeclaration" || n.type === "ClassExpression") {
        if (n.abstract) drop(firstToken(n.start, n.body.start, t => t === "abstract"));
        if (n.implements?.length) {
          const keyword = firstToken(n.superClass?.end ?? n.id?.end ?? n.start,
            n.implements[0].start, t => t === "implements");
          if (keyword) remove(keyword.start, n.body.start);
        }
      } else if (n.type.startsWith("Class") && n.key) {
        if (n.abstract) return fit(n, ";");
        for (let i = tokenAt(n.start); i < tokens.length && tokens[i].end <= n.key.start; i++) {
          if (modifiers.has(slice(tokens[i]))) drop(tokens[i]);
        }
        if (n.optional || n.definite)
          drop(firstToken(n.key.end, n.end, t => t === "?" || t === "!"));
      } else if (n.type === "Identifier" && (n.optional || parent?.definite)) {
        drop(firstToken(n.start, n.typeAnnotation?.start ?? n.end, t => t === "?" || t === "!"));
      }
      const thisParam = n.params?.[0];
      if (thisParam?.name === "this" && thisParam.typeAnnotation) {
        const comma = firstToken(thisParam.end, n.params[1]?.start ?? n.end, t => t === "," || t === ")");
        remove(thisParam.start, comma && slice(comma) === "," ? comma.end : thisParam.end);
      }

      function child(item) {
        if (!item || typeof item.type !== "string" || item.start === undefined) return;
        edits.push({start: item.start, end: item.end, node: item});
      }
      for (const key of Object.keys(n)) {
        if (metadata.has(key) || key === "implements") continue;
        const value = n[key];
        if (Array.isArray(value)) value.forEach(child);
        else child(value);
      }
      if (!edits.length) return slice(n);
      edits.sort((a, b) => a.start - b.start || b.end - a.end);
      let pos = n.start, result = "";
      for (const edit of edits) {
        if (edit.start < pos) continue;
        result += source.slice(pos, edit.start) + (edit.node ? lower(edit.node, n) : edit.text);
        pos = edit.end;
      }
      result += source.slice(pos, n.end);
      // Prevent an expression on the next line from being attached to the
      // previous expression after its trailing TypeScript syntax was removed.
      if (statements.has(n.type) && source[n.end - 1] !== ";" &&
          !["ForStatement", "ForInStatement", "ForOfStatement"].includes(parent?.type)) {
        const next = tokens[tokenAt(n.end)];
        if (next && next.loc.start.line > n.loc.end.line && /^[([\u0060+\-/]/.test(slice(next))) result += ";";
      }
      return result;
    }
    const output = lower(ast.program);
    return (hasESM ? '"use strict"; ' : "") + output;
  };
})(exports.parse)
