import Foundation

/**
 * The film series whose names don't say which films are theirs, or in what order: Aliens, 2 Fast 2 Furious, Raiders of the Lost Ark.
 * The servers don't say either. Other series go by their films' names (`TitleLookup.sequels`), and so does a film newer than a
 * series' last here, so one missing from it is found where its name has a number or a subtitle.
 *
 * A line is the names a series is asked for by, then its films as they came out; "/" is between names a film goes by. A series
 * marked "~" isn't counted where only a number is said, as Star Wars 4 is an episode's.
 */
struct FilmSeries {
    struct Film {
        let names: [String]
        let year: Int

        /// Servers give the year of a festival or of a country's own release.
        func isYear(_ other: Int?) -> Bool { other.map { abs($0 - year) <= 1 } ?? false }
    }

    let films: [Film]
    let isNumbered: Bool

    static func named(_ said: String) -> FilmSeries? { all[key(said)] }

    /// The films or shows a name was made again as, under another: The Amazing Spider-Man.
    static func reboots(of said: String, shows: Bool) -> [Film] { (shows ? showReboots : filmReboots)[key(said)]?.films ?? [] }

    func has(_ name: String, year: Int?) -> Bool {
        films.contains { film in film.isYear(year) && film.names.contains { Self.key($0) == Self.key(name) } }
    }

    /// Whether the series is called what its first film is, as Scream is. Hannibal isn't, whose name alone may as well be a show's.
    func isNamed(_ name: String) -> Bool { films.first?.names.contains { Self.key($0) == Self.key(name) } ?? false }

    static func key(_ name: String) -> String {
        let words = TitleLookup.words(name)
        return (words.first == "the" ? Array(words.dropFirst()) : words).joined(separator: " ")
    }

    static let all = read(list)
    private static let filmReboots = read(filmRebootList)
    private static let showReboots = read(showRebootList)

    private static func read(_ list: String) -> [String: FilmSeries] {
        var all: [String: FilmSeries] = [:]
        for line in list.split(separator: "\n") {
            let sides = line.components(separatedBy: " = ")
            guard sides.count == 2 else { continue }
            let films = sides[1].components(separatedBy: "; ").compactMap { film -> Film? in
                guard film.hasSuffix(")"), let open = film.lastIndex(of: "("), let year = Int(film[film.index(after: open)...].dropLast()) else { return nil }
                return Film(names: film[..<open].trimmingCharacters(in: .whitespaces).components(separatedBy: " / "), year: year)
            }
            let isNumbered = !sides[0].hasPrefix("~")
            for name in sides[0].trimmingCharacters(in: CharacterSet(charactersIn: "~ ")).components(separatedBy: ", ") {
                all[key(name)] = FilmSeries(films: films, isNumbered: isNumbered)
            }
        }
        return all
    }

    /// Each start over under a new name, or where only some of several are one. Those that kept the name need no line: RoboCop.
    private static let filmRebootList = """
    Batman = Batman Begins (2005); The Batman (2022)
    Dungeons and Dragons = Dungeons & Dragons: Honor Among Thieves (2023)
    Fantastic Four = Fantastic Four (2015); The Fantastic Four: First Steps (2025)
    Hitman = Hitman: Agent 47 (2015)
    Hulk = The Incredible Hulk (2008)
    Jack Ryan = Jack Ryan: Shadow Recruit (2014)
    James Bond, Bond, 007 = Casino Royale (2006)
    Judge Dredd = Dredd (2012)
    Jumanji = Jumanji: Welcome to the Jungle (2017)
    Jurassic Park = Jurassic World (2015)
    King Kong = King Kong (2005); Kong: Skull Island (2017)
    Mad Max = Mad Max: Fury Road (2015)
    Planet of the Apes = Planet of the Apes (2001); Rise of the Planet of the Apes (2011)
    Punisher = The Punisher (2004); Punisher: War Zone (2008)
    Resident Evil = Resident Evil: Welcome to Raccoon City (2021); Resident Evil (2026)
    Scooby-Doo = Scoob! (2020)
    Snow White, Snow White and the Seven Dwarfs = Snow White (2025)
    Spider-Man = The Amazing Spider-Man (2012); Spider-Man: Homecoming (2017)
    Star Trek = Star Trek (2009)
    Superman = Man of Steel (2013); Superman (2025)
    Terminator = Terminator Genisys (2015)
    Tomb Raider, Lara Croft, Lara Croft Tomb Raider = Tomb Raider (2018)
    Transformers = Bumblebee (2018)
    """

    private static let showRebootList = """
    Beverly Hills 90210, 90210 = 90210 (2008)
    Boy Meets World = Girl Meets World (2014)
    Fresh Prince, Fresh Prince of Bel-Air = Bel-Air (2022)
    Full House = Fuller House (2016)
    Sabrina, Sabrina the Teenage Witch = Chilling Adventures of Sabrina (2018)
    Sex and the City = And Just Like That... (2021)
    That '70s, That '70s Show = That '90s Show (2023)
    Walker Texas Ranger = Walker (2021)
    """

    private static let list = """
    Alien = Alien (1979); Aliens (1986); Alien³ / Alien 3 (1992); Alien Resurrection / Alien: Resurrection (1997); Prometheus (2012); Alien: Covenant (2017); Alien: Romulus (2024)
    American Pie = American Pie (1999); American Pie 2 (2001); American Wedding / American Pie: The Wedding (2003); American Reunion / American Pie: Reunion (2012)
    Annabelle = Annabelle (2014); Annabelle: Creation (2017); Annabelle Comes Home (2019)
    Austin Powers = Austin Powers: International Man of Mystery (1997); Austin Powers: The Spy Who Shagged Me (1999); Austin Powers in Goldmember (2002)
    Avengers = The Avengers / Marvel's The Avengers (2012); Avengers: Age of Ultron (2015); Avengers: Infinity War (2018); Avengers: Endgame (2019); Avengers: Doomsday (2026)
    Bad Boys = Bad Boys (1995); Bad Boys II (2003); Bad Boys for Life (2020); Bad Boys: Ride or Die (2024)
    Batman = Batman (1989); Batman Returns (1992); Batman Forever (1995); Batman & Robin (1997); Batman Begins (2005); The Dark Knight (2008); The Dark Knight Rises (2012); The Batman (2022)
    Bourne, Jason Bourne = The Bourne Identity (2002); The Bourne Supremacy (2004); The Bourne Ultimatum (2007); The Bourne Legacy (2012); Jason Bourne (2016)
    Bridget Jones = Bridget Jones's Diary (2001); Bridget Jones: The Edge of Reason (2004); Bridget Jones's Baby (2016); Bridget Jones: Mad About the Boy (2025)
    Captain America = Captain America: The First Avenger (2011); Captain America: The Winter Soldier (2014); Captain America: Civil War (2016); Captain America: Brave New World (2025)
    Dark Knight, Dark Knight trilogy = Batman Begins (2005); The Dark Knight (2008); The Dark Knight Rises (2012)
    Deadpool = Deadpool (2016); Deadpool 2 (2018); Deadpool & Wolverine (2024)
    Die Hard = Die Hard (1988); Die Hard 2 (1990); Die Hard with a Vengeance / Die Hard: With a Vengeance (1995); Live Free or Die Hard / Die Hard 4.0 (2007); A Good Day to Die Hard (2013)
    Doctor Strange = Doctor Strange (2016); Doctor Strange in the Multiverse of Madness (2022)
    Evil Dead = The Evil Dead (1981); Evil Dead II (1987); Army of Darkness (1992); Evil Dead (2013); Evil Dead Rise (2023); Evil Dead Burn (2026)
    Expendables = The Expendables (2010); The Expendables 2 (2012); The Expendables 3 (2014); Expend4bles / The Expendables 4 (2023)
    Fast and Furious, Fast and the Furious = The Fast and the Furious (2001); 2 Fast 2 Furious (2003); The Fast and the Furious: Tokyo Drift (2006); Fast & Furious (2009); Fast Five (2011); Fast & Furious 6 (2013); Furious 7 / Fast & Furious 7 (2015); The Fate of the Furious / Fast & Furious 8 (2017); F9 / Fast & Furious 9 / F9: The Fast Saga (2021); Fast X (2023)
    Final Destination = Final Destination (2000); Final Destination 2 (2003); Final Destination 3 (2006); The Final Destination (2009); Final Destination 5 (2011); Final Destination Bloodlines / Final Destination: Bloodlines (2025)
    Finding Nemo = Finding Nemo (2003); Finding Dory (2016)
    Halloween = Halloween (1978); Halloween II (1981); Halloween III: Season of the Witch (1982); Halloween 4: The Return of Michael Myers (1988); Halloween 5: The Revenge of Michael Myers / Halloween 5 (1989); Halloween: The Curse of Michael Myers (1995); Halloween H20: 20 Years Later (1998); Halloween: Resurrection (2002); Halloween (2007); Halloween II (2009); Halloween (2018); Halloween Kills (2021); Halloween Ends (2022)
    Hannibal, Hannibal Lecter = The Silence of the Lambs (1991); Hannibal (2001); Red Dragon (2002); Hannibal Rising (2007)
    Has Fallen, Olympus Has Fallen = Olympus Has Fallen (2013); London Has Fallen (2016); Angel Has Fallen (2019)
    Indiana Jones = Raiders of the Lost Ark (1981); Indiana Jones and the Temple of Doom (1984); Indiana Jones and the Last Crusade (1989); Indiana Jones and the Kingdom of the Crystal Skull (2008); Indiana Jones and the Dial of Destiny (2023)
    Iron Man = Iron Man (2008); Iron Man 2 (2010); Iron Man 3 (2013)
    Jackass = Jackass: The Movie (2002); Jackass Number Two (2006); Jackass 3D / Jackass 3-D / Jackass 3 (2010); Jackass Forever (2022)
    ~James Bond, Bond, 007 = Dr. No (1962); From Russia with Love (1963); Goldfinger (1964); Thunderball (1965); You Only Live Twice (1967); On Her Majesty's Secret Service (1969); Diamonds Are Forever (1971); Live and Let Die (1973); The Man with the Golden Gun (1974); The Spy Who Loved Me (1977); Moonraker (1979); For Your Eyes Only (1981); Octopussy (1983); A View to a Kill (1985); The Living Daylights (1987); Licence to Kill (1989); GoldenEye (1995); Tomorrow Never Dies (1997); The World Is Not Enough (1999); Die Another Day (2002); Casino Royale (2006); Quantum of Solace (2008); Skyfall (2012); Spectre (2015); No Time to Die (2021)
    Jump Street, 21 Jump Street = 21 Jump Street (2012); 22 Jump Street (2014)
    Jurassic Park, Jurassic = Jurassic Park (1993); The Lost World: Jurassic Park (1997); Jurassic Park III (2001); Jurassic World (2015); Jurassic World: Fallen Kingdom (2018); Jurassic World Dominion (2022); Jurassic World Rebirth / Jurassic World: Rebirth (2025)
    Jurassic World = Jurassic World (2015); Jurassic World: Fallen Kingdom (2018); Jurassic World Dominion (2022); Jurassic World Rebirth / Jurassic World: Rebirth (2025)
    Karate Kid = The Karate Kid (1984); The Karate Kid Part II (1986); The Karate Kid Part III (1989); The Next Karate Kid (1994); The Karate Kid (2010); Karate Kid: Legends (2025)
    Kingsman = Kingsman: The Secret Service (2014); Kingsman: The Golden Circle (2017); The King's Man (2021)
    Knives Out, Benoit Blanc = Knives Out (2019); Glass Onion: A Knives Out Mystery / Glass Onion (2022); Wake Up Dead Man: A Knives Out Mystery / Wake Up Dead Man (2025)
    Mad Max = Mad Max (1979); Mad Max 2 / Mad Max 2: The Road Warrior / The Road Warrior (1981); Mad Max Beyond Thunderdome (1985); Mad Max: Fury Road (2015); Furiosa: A Mad Max Saga / Furiosa (2024)
    Meet the Parents, Fockers = Meet the Parents (2000); Meet the Fockers (2004); Little Fockers (2010); Focker-in-Law (2026)
    Monsters Inc = Monsters, Inc. (2001); Monsters University (2013)
    Narnia, Chronicles of Narnia = The Chronicles of Narnia: The Lion, the Witch and the Wardrobe (2005); The Chronicles of Narnia: Prince Caspian (2008); The Chronicles of Narnia: The Voyage of the Dawn Treader (2010)
    Ocean's, Oceans, Ocean's Eleven = Ocean's Eleven (2001); Ocean's Twelve (2004); Ocean's Thirteen (2007); Ocean's 8 / Ocean's Eight (2018)
    Paddington = Paddington (2014); Paddington 2 (2017); Paddington in Peru (2024)
    Planet of the Apes = Planet of the Apes (1968); Beneath the Planet of the Apes (1970); Escape from the Planet of the Apes (1971); Conquest of the Planet of the Apes (1972); Battle for the Planet of the Apes (1973); Planet of the Apes (2001); Rise of the Planet of the Apes (2011); Dawn of the Planet of the Apes (2014); War for the Planet of the Apes (2017); Kingdom of the Planet of the Apes (2024)
    Predator = Predator (1987); Predator 2 (1990); Predators (2010); The Predator (2018); Prey (2022); Predator: Killer of Killers (2025); Predator: Badlands (2025)
    Rambo = First Blood / Rambo: First Blood (1982); Rambo: First Blood Part II (1985); Rambo III (1988); Rambo (2008); Rambo: Last Blood (2019)
    Rocky = Rocky (1976); Rocky II (1979); Rocky III (1982); Rocky IV (1985); Rocky V (1990); Rocky Balboa (2006)
    Saw = Saw (2004); Saw II (2005); Saw III (2006); Saw IV (2007); Saw V (2008); Saw VI (2009); Saw 3D / Saw 3D: The Final Chapter (2010); Jigsaw (2017); Spiral: From the Book of Saw / Spiral (2021); Saw X (2023)
    Scream = Scream (1996); Scream 2 (1997); Scream 3 (2000); Scream 4 (2011); Scream (2022); Scream VI (2023); Scream 7 (2026)
    Shrek = Shrek (2001); Shrek 2 (2004); Shrek the Third (2007); Shrek Forever After (2010)
    Silent Hill = Silent Hill (2006); Silent Hill: Revelation / Silent Hill: Revelation 3D (2012); Return to Silent Hill (2026)
    ~Star Wars = Star Wars / Star Wars: Episode IV - A New Hope (1977); The Empire Strikes Back / Star Wars: Episode V - The Empire Strikes Back (1980); Return of the Jedi / Star Wars: Episode VI - Return of the Jedi (1983); Star Wars: Episode I - The Phantom Menace (1999); Star Wars: Episode II - Attack of the Clones (2002); Star Wars: Episode III - Revenge of the Sith (2005); Star Wars: The Force Awakens / Star Wars: Episode VII - The Force Awakens (2015); Rogue One: A Star Wars Story / Rogue One (2016); Star Wars: The Last Jedi / Star Wars: Episode VIII - The Last Jedi (2017); Solo: A Star Wars Story (2018); Star Wars: The Rise of Skywalker / Star Wars: Episode IX - The Rise of Skywalker (2019); The Mandalorian and Grogu / Star Wars: The Mandalorian and Grogu (2026)
    Terminator = The Terminator (1984); Terminator 2: Judgment Day (1991); Terminator 3: Rise of the Machines (2003); Terminator Salvation (2009); Terminator Genisys (2015); Terminator: Dark Fate (2019)
    Train to Busan = Train to Busan (2016); Peninsula / Train to Busan 2: Peninsula / Train to Busan Presents: Peninsula (2020)
    Transporter = The Transporter (2002); Transporter 2 (2005); Transporter 3 (2008); The Transporter Refueled (2015)
    Twilight, Twilight Saga = Twilight (2008); The Twilight Saga: New Moon (2009); The Twilight Saga: Eclipse (2010); The Twilight Saga: Breaking Dawn – Part 1 (2011); The Twilight Saga: Breaking Dawn – Part 2 (2012)
    Wreck-It Ralph = Wreck-It Ralph (2012); Ralph Breaks the Internet (2018)
    X-Men = X-Men (2000); X2 / X-Men 2 / X2: X-Men United (2003); X-Men: The Last Stand (2006); X-Men: First Class (2011); X-Men: Days of Future Past (2014); X-Men: Apocalypse (2016); Dark Phoenix / X-Men: Dark Phoenix (2019)
    xXx = xXx (2002); xXx: State of the Union (2005); xXx: Return of Xander Cage (2017)
    28 Days Later, 28 Years Later = 28 Days Later (2002); 28 Weeks Later (2007); 28 Years Later (2025); 28 Years Later: The Bone Temple (2026)
    """
}
