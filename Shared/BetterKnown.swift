// Written by scripts/better-known.py, from Wikidata (CC0). Don't edit it: run that instead.
import Foundation

/// The names a film and a show share where one is clearly the better known, at least 3 times over by its pages on the
/// Wikipedias, so that Siri doesn't ask between Friends and a film of 1912. The servers don't say.
enum BetterKnown {
    static func isShow(_ said: String) -> Bool { shows.contains(FilmSeries.key(said)) }
    static func isFilm(_ said: String) -> Bool { films.contains(FilmSeries.key(said)) }

    private static func names(_ list: String) -> Set<String> { Set(list.split(separator: "\n").map { FilmSeries.key(String($0)) }) }

    private static let shows = names("""
    24
    all in the family
    bates motel
    berlin
    billions
    blacklist
    bones
    boys
    castle
    chosen
    chuck
    clarence
    dark
    doctor who
    echo
    euphoria
    firefly
    forever
    friends
    good doctor
    happy days
    heirs
    heroes
    house of cards
    i claudius
    joey
    kim possible
    knight rider
    la linea
    law and order
    lucifer
    marco polo
    monk
    neighbours
    office
    once upon a time
    prisoner
    roswell
    shameless
    supernatural
    walking dead
    wheel of time
    x files
    """)

    private static let films = names("""
    10 things i hate about you
    20 000 leagues under the sea
    a christmas carol
    a place in the sun
    about time
    abyss
    accused
    ace ventura pet detective
    adventures of robin hood
    aladdin
    alice in wonderland
    all about eve
    alvin and the chipmunks
    amadeus
    amazing spider man
    american gigolo
    around the world in 80 days
    astro boy
    avengers
    bad guys
    bad teacher
    batman and robin
    beast
    beauty and the beast
    beethoven
    ben hur
    black narcissus
    black panther
    blonde
    braindead
    brave
    breathless
    bus stop
    cape fear
    chronicle
    cinderella
    cinderella man
    circle
    civil war
    cleopatra
    clueless
    collateral
    collector
    conqueror
    crash
    cube
    dangerous liaisons
    das boot
    dead ringers
    decameron
    devil
    devils
    diary of anne frank
    doctor zhivago
    doubt
    drive
    eagle
    eclipse
    elle
    elvis
    exorcist
    family
    fantastic four
    fatal attraction
    first wives club
    flash gordon
    four weddings and a funeral
    free willy
    fury
    game
    generals daughter
    ghost in the shell
    ghostbusters
    ghosted
    giant
    godzilla
    gold rush
    green hornet
    guardians of the galaxy
    hand of god
    haunting
    hercules
    hero
    hitchhikers guide to the galaxy
    hostage
    how the west was won
    howards end
    hugo
    i am legend
    i am sam
    i know what you did last summer
    i spy
    identity
    idiot
    immortals
    in the heat of the night
    incredible hulk
    inside man
    insider
    interview with the vampire
    iron man
    island
    jack and jill
    jumanji
    jungle book
    king arthur
    labyrinth
    land before time
    last tycoon
    leopard
    les miserables
    life is beautiful
    little mermaid
    lol
    lone ranger
    love story
    lover
    man on fire
    man who fell to earth
    manhattan
    marie antoinette
    mask
    melancholia
    mercy
    minority report
    moby dick
    monsters vs aliens
    mosquito coast
    mother
    mr and mrs smith
    mummy
    muppets
    my fair lady
    my little pony equestria girls
    naked city
    name of the rose
    napoleon
    neighbors
    net
    neverending story
    next
    nine
    no mans land
    notorious
    odyssey
    oliver twist
    one
    one fine day
    paddington
    persona
    peter pan
    peter rabbit
    picnic at hanging rock
    pinocchio
    planet of the apes
    player
    police story
    quo vadis
    rabbit hole
    rainmaker
    ransom
    red balloon
    revenant
    richie rich
    robin hood
    robocop
    rocketeer
    roommate
    rosemarys baby
    rush
    rush hour
    scent of a woman
    sense and sensibility
    shazam
    shining
    snatch
    spiral
    split
    stalker
    street fighter
    stuart little
    superman
    suspicion
    taken
    tarzan
    taxi driver
    thirteen
    time bandits
    tinker tailor soldier spy
    titanic
    tourist
    training day
    tremors
    true lies
    untouchables
    van helsing
    vanity fair
    wanted
    war of the worlds
    way we were
    weird science
    wings
    witch
    witness for the prosecution
    yearling
    zootopia
    """)
}
