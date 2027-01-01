package au.com.sharpblue.veyra.tv.slideshow

/**
 * What to search a photo library for, to find pictures that go with a song:
 * its title, and the things its lyrics mention that a photo could show.
 */
object SongWords {
    /** "Paint It Black (Mono Version) - 2002 Remaster" is "Paint It Black". */
    fun title(title: String): String? =
        title.replace(Regex("""\s*[(\[][^)\]]*[)\]]"""), "")
            .replace(Regex("""\s+[-–—]\s+.*$"""), "")
            .trim().takeIf { it.length >= 2 }

    /**
     * Up to [most] words from the lyrics that a photo could show, in the order
     * they're first sung. A word sung more often comes before one sung once.
     */
    fun picturable(lyrics: List<String>, most: Int = 4): List<String> {
        val first = LinkedHashMap<String, Int>()
        val times = HashMap<String, Int>()
        for (line in lyrics) {
            for (raw in Regex("""[\p{L}']+""").findAll(line.lowercase())) {
                val word = thing(raw.value.trim('\'')) ?: continue
                first.putIfAbsent(word, first.size)
                times.merge(word, 1, Int::plus)
            }
        }
        // The most sung, then shown in the song's order.
        return first.keys.sortedByDescending { times[it] }.take(most).sortedBy { first[it] }
    }

    /** The word, or its singular, if it's one a photo could show. */
    private fun thing(word: String): String? = when {
        word in THINGS -> word
        word.endsWith("ies") && word.dropLast(3) + "y" in THINGS -> word.dropLast(3) + "y"
        word.endsWith("es") && word.dropLast(2) in THINGS -> word.dropLast(2)
        word.endsWith("s") && word.dropLast(1) in THINGS -> word.dropLast(1)
        else -> null
    }

    // Things with a look: places, weather, nature, animals, vehicles, objects.
    // Feelings and actions ("love", "run") find nothing in particular.
    private val THINGS = """
        sun sunshine sunset sunrise moon moonlight star sky cloud rain storm thunder lightning snow ice wind fog rainbow
        sea ocean beach sand wave shore island river lake stream waterfall water bay harbour harbor coast
        mountain hill valley cliff desert forest wood woods tree leaf flower rose garden field meadow grass
        city town street road highway bridge tower building house home church chapel castle station
        train car truck bus boat ship plane airplane bicycle bike motorcycle
        dog cat horse bird bee butterfly fish cow sheep
        fire candle light lights lamp window door wall mirror clock bell
        night morning evening summer winter autumn spring christmas
        baby child children girl boy man woman mother father family wedding bride
        guitar piano drum dance party crowd stage
        dress hat shoes coat ring diamond gold silver
        wine beer coffee cake food
        park pool stairs roof room bed kitchen table chair
        smile face eyes hands kiss friends
    """.trim().split(Regex("""\s+""")).toSet()
}
