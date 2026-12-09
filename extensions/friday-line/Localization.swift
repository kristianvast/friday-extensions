import Foundation

/// English only inside Friday: an extension has no bundle of its own for
/// Tendedero's translations, so `L` keeps its call sites and returns the text.
func L(_ english: String) -> String { english }
