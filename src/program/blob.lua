--- Files inside of a program. The assembler copies them in (`.incbin`): as a C array, a library of 1 MB would be
--- 5 MB of numbers for the compiler to parse.
const support = require("sea.support")

const TEMPLATE = [[

#if defined(__APPLE__)
__asm__(".globl _@SYMBOL@_start\n_@SYMBOL@_start:\n.incbin \"@PATH@\"\n.globl _@SYMBOL@_end\n_@SYMBOL@_end:\n");
#elif defined(__ELF__)
__asm__(".globl @SYMBOL@_start\n.hidden @SYMBOL@_start\n@SYMBOL@_start:\n.incbin \"@PATH@\"\n.globl @SYMBOL@_end\n.hidden @SYMBOL@_end\n@SYMBOL@_end:\n");
#else
__asm__(".globl @SYMBOL@_start\n@SYMBOL@_start:\n.incbin \"@PATH@\"\n.globl @SYMBOL@_end\n@SYMBOL@_end:\n");
#endif
extern const unsigned char @SYMBOL@_start[];
extern const unsigned char @SYMBOL@_end[];
]]

--- C declarations which link a file into the program between `<symbol>_start` and `<symbol>_end`. Mach-O
--- prefixes C symbols with `_`. On ELF the symbols are hidden so a shared library never exports them (two
--- libraries of sea in one process would otherwise both define them).
---@param symbol string
---@param file string
---@return string
return function(symbol, file)
	-- Forward slashes keep the path valid in .incbin on Windows.
	return support.fill(TEMPLATE, { SYMBOL = symbol, PATH = (file:gsub("\\", "/"):gsub('"', '\\"')) })
end
