package matchbox

/*
	target
	======
	Determines what target backend is built
*/


VITA :: #config(MATCHBOX_VITA, false)

// PC and Android: the targets that draw through NRI and share its files (*_nri.odin). A `when` needs a constant
NRI_TARGET :: ODIN_OS == .Windows || ODIN_PLATFORM_SUBTARGET == .Android

#assert(!(VITA && ODIN_MICROARCH_STRING == "mpcore"), "Vita build with the 3DS microarch")
#assert(!(!VITA && ODIN_MICROARCH_STRING == "cortex-a9"), "3DS build with the Vita microarch: pass -define:MATCHBOX_VITA=true")
