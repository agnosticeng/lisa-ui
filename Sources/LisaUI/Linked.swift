#if os(iOS)
// The engine is in the app on iOS, which loads no library it downloads: engine.h takes lisa-text's functions from the
// LisaText framework. Importing it here, apart from CLisa, which declares the same, links the system frameworks it needs.
import LisaText
#endif
