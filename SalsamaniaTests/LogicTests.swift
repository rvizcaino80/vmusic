import AppKit
import XCTest
@testable import Salsamania

/// Pruebas de la lógica que no necesita audio ni la base de datos real.
final class LogicTests: XCTestCase {
    private func song(_ id: Int64, _ name: String, artists: [Int64] = [], tags: [Int64] = [], plays: Int = 0) -> Song {
        Song(id: id, ytid: "y\(id)", folder: "m1", name: name, duration: 200, start: nil, end: nil, speed: 0, durationOriginal: "",
             createdAt: Date(timeIntervalSince1970: 0), playCount: plays, cantante: nil, compositor: nil, note: nil, coverZoom: 0,
             artists: artists.map { Artist(id: $0, name: "Artista \($0)") }, tags: tags.map { Tag(id: $0, name: "tag\($0)") })
    }

    private func filter(_ songs: [Song], artists: Set<Int64> = [1, 2], allArtists: Bool = true, tags: Set<Int64>, allTags: Bool = false,
                        mode: MatchMode = .any, untagged: Bool = true, query: String = "") -> [Int64] {
        Library.filter(songs, artistIDs: artists, allArtists: allArtists, artistMode: .any, tagIDs: tags, allTags: allTags, tagMode: mode,
                       includeUntagged: untagged, query: query) { $0.searchKey }.map(\.id)
    }

    // MARK: - Cola

    func testMoveKeepsRelativeOrder() {
        let items = [1, 2, 3, 4, 5]
        XCTAssertEqual(QueueOps.move(items, selected: { [2, 4].contains($0) }, to: 0), [2, 4, 1, 3, 5])
        XCTAssertEqual(QueueOps.move(items, selected: { [2, 4].contains($0) }, to: 5), [1, 3, 5, 2, 4])
        XCTAssertEqual(QueueOps.move(items, selected: { $0 == 1 }, to: 3), [2, 3, 1, 4, 5])
        XCTAssertEqual(QueueOps.move(items, selected: { $0 == 9 }, to: 2), items)
        XCTAssertEqual(QueueOps.move(items, selected: { $0 == 5 }, to: 99), items)
    }

    func testShiftBlock() {
        let items = [1, 2, 3, 4, 5]
        XCTAssertEqual(QueueOps.shift(items, selected: { $0 == 3 }, by: -1), [1, 3, 2, 4, 5])
        XCTAssertEqual(QueueOps.shift(items, selected: { $0 == 3 }, by: 1), [1, 2, 4, 3, 5])
        XCTAssertEqual(QueueOps.shift(items, selected: { $0 == 1 }, by: -1), items)
        XCTAssertEqual(QueueOps.shift(items, selected: { $0 == 5 }, by: 1), items)
        XCTAssertEqual(QueueOps.shift(items, selected: { [2, 3].contains($0) }, by: 1), [1, 4, 2, 3, 5])
    }

    func testLeastPlayedFirstIsStable() {
        let items = [("a", 3), ("b", 0), ("c", 3), ("d", 1)]
        XCTAssertEqual(QueueOps.leastPlayedFirst(items) { $0.1 }.map(\.0), ["b", "d", "a", "c"])
    }

    // MARK: - Filtros de la biblioteca

    func testUntaggedSongStaysVisibleWithOnlyExcludedTags() {
        let songs = [song(1, "Con etiqueta", artists: [1], tags: [10]), song(2, "Sin etiqueta", artists: [1]), song(3, "Excluida", artists: [1], tags: [99])]
        XCTAssertEqual(filter(songs, tags: [10]), [1, 2])
        // Si el usuario está filtrando por etiqueta a propósito, la que no tiene etiquetas no aparece.
        XCTAssertEqual(filter(songs, tags: [10], untagged: false), [1])
    }

    func testTagModes() {
        let songs = [song(1, "A", tags: [10]), song(2, "B", tags: [10, 20]), song(3, "C", tags: [30])]
        XCTAssertEqual(filter(songs, tags: [10, 20]), [1, 2])
        XCTAssertEqual(filter(songs, tags: [10, 20], mode: .all), [2])
        XCTAssertEqual(filter(songs, tags: []), [])
    }

    func testSearchIgnoresAccentsAndCase() {
        let songs = [song(1, "Canción del Mariachi", tags: [10]), song(2, "Otra", tags: [10])]
        XCTAssertEqual(filter(songs, tags: [10], allTags: true, query: "cancion".normalizedForSearch), [1])
        XCTAssertEqual(filter(songs, tags: [10], allTags: true, query: "MARIACHI".normalizedForSearch), [1])
    }

    // MARK: - Enlaces y artistas

    func testVideoID() {
        XCTAssertEqual(Metadata.videoID(from: "https://music.youtube.com/watch?v=tdS3ijuqxW4&list=RDAMVMtdS3ijuqxW4"), "tdS3ijuqxW4")
        XCTAssertEqual(Metadata.videoID(from: "https://youtu.be/tdS3ijuqxW4?si=abc"), "tdS3ijuqxW4")
        XCTAssertEqual(Metadata.videoID(from: "https://www.youtube.com/shorts/tdS3ijuqxW4"), "tdS3ijuqxW4")
        XCTAssertNil(Metadata.videoID(from: "https://example.com/watch?v=tdS3ijuqxW4"))
        XCTAssertNil(Metadata.videoID(from: "https://www.youtube.com/watch?v=corto"))
    }

    func testYouTubeMusicCoverPage() {
        XCTAssertEqual(CoverResolver.youtubeMusicPage(videoID: "tdS3ijuqxW4")?.absoluteString,
                       "https://music.youtube.com/watch?v=tdS3ijuqxW4&list=RDAMVMtdS3ijuqxW4")
    }

    func testSplitArtists() {
        XCTAssertEqual(Metadata.splitArtists("Héctor Lavoe - Topic"), ["Héctor Lavoe"])
        XCTAssertEqual(Metadata.splitArtists("Wisin & Yandel feat. Romeo Santos"), ["Wisin", "Yandel", "Romeo Santos"])
        XCTAssertEqual(Metadata.splitArtists("Grupo Niche, grupo niche"), ["Grupo Niche"])
    }

    func testArtistMatcher() {
        let artists = [Artist(id: 1, name: "Richie Ray & Bobby Cruz"), Artist(id: 2, name: "Grupo Niche")]
        XCTAssertEqual(ArtistMatcher.match("grupo niche", in: artists)?.artist.id, 2)
        XCTAssertEqual(ArtistMatcher.match("grupo niche", in: artists)?.exact, true)
        XCTAssertEqual(ArtistMatcher.match("Richie Ray y Bobby Cruz", in: artists)?.artist.id, 1)
        XCTAssertNil(ArtistMatcher.match("Los Hermanos Lebrón", in: artists))
    }

    func testLibraryDragPayload() {
        XCTAssertEqual(LibraryDrag.songIDs(from: LibraryDrag.payload([3, 1, 2])), [3, 1, 2])
        XCTAssertEqual(LibraryDrag.songIDs(from: "texto cualquiera"), [])
    }

    // MARK: - Datos

    func testSQLDate() {
        let date = SQLDate.date("2025-04-28 14:56:48.930 +00:00")
        XCTAssertEqual(SQLDate.string(date), "2025-04-28 14:56:48.930 +00:00")
        XCTAssertEqual(SQLDate.date("no es una fecha"), .distantPast)
        XCTAssertEqual(SQLDate.date(nil), .distantPast)
    }

    func testBackupRetention() {
        // 8 copias de hoy y una por día de los 20 días anteriores.
        var names = (0..<8).map { String(format: "salsamania-2026-11-29T%02d-00-00.sqlite", 10 + $0) }
        names += (1...20).map { day -> String in
            let d = 29 - day
            return d > 0 ? String(format: "salsamania-2026-11-%02dT09-00-00.sqlite", d) : String(format: "salsamania-2026-10-%02dT09-00-00.sqlite", 31 + d)
        }
        let deleted = Set(Database.backupsToDelete(names))
        let kept = names.filter { !deleted.contains($0) }.sorted(by: >)
        // Las 5 más recientes de hoy + la última de cada uno de los 13 días anteriores.
        XCTAssertEqual(kept.count, 18)
        XCTAssertEqual(kept.first, "salsamania-2026-11-29T17-00-00.sqlite")
        XCTAssertTrue(deleted.contains("salsamania-2026-11-29T10-00-00.sqlite"))
        XCTAssertTrue(kept.contains("salsamania-2026-11-16T09-00-00.sqlite"))
        XCTAssertTrue(deleted.contains("salsamania-2026-11-15T09-00-00.sqlite"))
    }

    func testSongFormat() {
        XCTAssertEqual(Song.format(seconds: 0), "00:00")
        XCTAssertEqual(Song.format(seconds: 125.4), "02:05")
        XCTAssertEqual(Song.format(seconds: -3), "00:00")
    }
}

/// Pruebas del armado de sets, el tempo y la tonalidad.
final class MixLogicTests: XCTestCase {
    private func song(_ id: Int64, tag: Int64, artist: Int64, seconds: Int = 180, plays: Int = 0, bpm: Double? = nil) -> Song {
        var s = Song(id: id, ytid: "y\(id)", folder: "m1", name: "Canción \(id)", duration: seconds, start: nil, end: nil, speed: 0,
                     durationOriginal: "", createdAt: Date(timeIntervalSince1970: 0), playCount: plays, cantante: nil, compositor: nil,
                     note: nil, coverZoom: 0, artists: [Artist(id: artist, name: "Artista \(artist)")], tags: [Tag(id: tag, name: "tag\(tag)")])
        s.bpm = bpm
        return s
    }

    func testSetBlocksReachTargetWithoutRepeating() {
        let songs = (1...20).map { song(Int64($0), tag: 1, artist: Int64($0)) } + (21...30).map { song(Int64($0), tag: 2, artist: Int64($0)) }
        let groups = SetBuilder.build(songs: songs, blocks: [.init(tagID: 1, minutes: 15), .init(tagID: 2, minutes: 9), .init(tagID: 1, minutes: 6)],
                                      options: .init(measure: .minutes))
        XCTAssertEqual(groups.map(\.count), [5, 3, 2])
        let ids = groups.flatMap { $0 }.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(groups[1].allSatisfy { $0.tags.first?.id == 2 })
    }

    func testSetPrefersLeastPlayedAndAvoidsSameArtist() {
        let songs = [song(1, tag: 1, artist: 7, plays: 9), song(2, tag: 1, artist: 7, plays: 0), song(3, tag: 1, artist: 7, plays: 1), song(4, tag: 1, artist: 8, plays: 5)]
        let chosen = SetBuilder.build(songs: songs, blocks: [.init(tagID: 1, minutes: 9)], options: .init(measure: .minutes))[0]
        // La menos reproducida primero; la segunda no puede ser del mismo artista si hay otra opción.
        XCTAssertEqual(chosen.map(\.id), [2, 4, 3])
    }

    func testSetRespectsExclusionsAndShortPools() {
        let songs = [song(1, tag: 1, artist: 1), song(2, tag: 1, artist: 2)]
        let chosen = SetBuilder.build(songs: songs, blocks: [.init(tagID: 1, minutes: 60)], options: .init(measure: .minutes), excluding: [1])[0]
        XCTAssertEqual(chosen.map(\.id), [2])
    }

    func testSetSortsByTempo() {
        let songs = [song(1, tag: 1, artist: 1, bpm: 120), song(2, tag: 1, artist: 2, bpm: 90), song(3, tag: 1, artist: 3, bpm: nil)]
        var options = SetBuilder.Options()
        options.sortByTempo = true
        options.measure = .minutes
        XCTAssertEqual(SetBuilder.build(songs: songs, blocks: [.init(tagID: 1, minutes: 9)], options: options)[0].map(\.id), [2, 1, 3])
    }

    func testSetBlocksByNumberOfSongs() {
        let songs = (1...20).map { song(Int64($0), tag: 1, artist: Int64($0)) } + (21...22).map { song(Int64($0), tag: 2, artist: Int64($0)) }
        // Por defecto los bloques se miden en canciones; los minutos no cuentan.
        let groups = SetBuilder.build(songs: songs, blocks: [.init(tagID: 1, minutes: 5, songs: 4), .init(tagID: 2, minutes: 5, songs: 6), .init(tagID: 1, minutes: 5, songs: 1)],
                                      options: .init())
        // El segundo bloque se queda corto: solo hay dos canciones con esa etiqueta.
        XCTAssertEqual(groups.map(\.count), [4, 2, 1])
        let ids = groups.flatMap { $0 }.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testSetRepeatsBlocksUntilSongsRunOut() {
        let songs = (1...20).map { song(Int64($0), tag: 1, artist: Int64($0)) } + (21...25).map { song(Int64($0), tag: 2, artist: Int64($0)) }
        var options = SetBuilder.Options()
        options.repeatBlocks = true
        let groups = SetBuilder.build(songs: songs, blocks: [.init(tagID: 1, minutes: 5, songs: 3), .init(tagID: 2, minutes: 5, songs: 2)], options: options)
        // Tres vueltas; en la tercera el segundo bloque solo consigue una canción y el set termina ahí.
        XCTAssertEqual(groups.map(\.count), [3, 2, 3, 2, 3, 1])
        let ids = groups.flatMap { $0 }.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testContinuousMixGoesByRounds() {
        let songs = (1...10).map { song(Int64($0), tag: 1, artist: Int64($0)) } + (11...20).map { song(Int64($0), tag: 2, artist: Int64($0)) }
            + (21...25).map { song(Int64($0), tag: 3, artist: Int64($0)) }
        var run = ContinuousMix.Run()
        // El género 1 tiene tandas de 3 y el 2 de 1; el 3 está en 0 y nunca sale.
        // La primera vuelta arranca con el género de lo que suena (2).
        let picked = ContinuousMix.pick(count: 9, from: songs, sizes: [1: 3, 2: 1, 3: 0], run: &run, startTag: 2, shuffle: { $0 })
        // Segunda vuelta: no repite el género que cerró la anterior (1), así que empieza por el 2.
        XCTAssertEqual(picked.map { $0.tags[0].id }, [2, 1, 1, 1, 2, 1, 1, 1, 2])
        XCTAssertEqual(Set(picked.map(\.id)).count, 9)
        // La vuelta queda a medias y la siguiente llamada la continúa con el género pendiente.
        XCTAssertEqual(run.tagID, 2)
        XCTAssertEqual(run.remaining, 0)
        XCTAssertEqual(run.pending, [1])
        let rest = songs.filter { song in !picked.contains { $0.id == song.id } }
        let more = ContinuousMix.pick(count: 3, from: rest, sizes: [1: 3, 2: 1, 3: 0], run: &run, shuffle: { $0 })
        XCTAssertEqual(more.map { $0.tags[0].id }, [1, 1, 1])
    }

    func testAutoTailStart() {
        // true = automática. Lo manual «al final» entra delante del bloque final de automáticas.
        XCTAssertEqual(QueueOps.autoTailStart([false, false, true, true]) { $0 }, 2)
        XCTAssertEqual(QueueOps.autoTailStart([true, false, true]) { $0 }, 2)
        XCTAssertEqual(QueueOps.autoTailStart([true, true]) { $0 }, 0)
        XCTAssertEqual(QueueOps.autoTailStart([true, false]) { $0 }, 2)
        XCTAssertEqual(QueueOps.autoTailStart([Bool]()) { $0 }, 0)
    }

    func testContinuousMixKeepsRoundsOneByOne() {
        // Reponer de una en una da el mismo orden de géneros que pedir la tanda entera.
        let songs = (1...10).map { song(Int64($0), tag: 1, artist: Int64($0)) } + (11...20).map { song(Int64($0), tag: 2, artist: Int64($0)) }
        var run = ContinuousMix.Run()
        var pool = songs
        var tags: [Int64] = []
        for _ in 0..<8 {
            let picked = ContinuousMix.pick(count: 1, from: pool, sizes: [1: 3, 2: 1], run: &run, startTag: 2, shuffle: { $0 })
            XCTAssertEqual(picked.count, 1)
            tags.append(picked[0].tags[0].id)
            pool.removeAll { $0.id == picked[0].id }
        }
        XCTAssertEqual(tags, [2, 1, 1, 1, 2, 1, 1, 1])
    }

    func testContinuousMixStopsWithoutSongs() {
        let songs = (1...4).map { song(Int64($0), tag: 3, artist: Int64($0)) }
        var run = ContinuousMix.Run()
        XCTAssertTrue(ContinuousMix.pick(count: 5, from: songs, sizes: [1: 2, 3: 0], run: &run).isEmpty)
        // Con un solo género con tanda, las vueltas se repiten con él hasta agotarlo.
        XCTAssertEqual(ContinuousMix.pick(count: 5, from: songs, sizes: [3: 2], run: &run).count, 4)
    }

    func testImportListParsesStandardJSON() throws {
        let json = """
        { "nombre": "Prueba", "fuente": "Aquí",
          "canciones": [ { "artista": "Uno", "titulo": "Primera" },
                         { "artista": ["Dos", "Tres"], "titulo": "Segunda", "enlace": "https://youtu.be/abcdefghijk" },
                         { "titulo": "Sin artista" } ] }
        """
        let list = try ListImport.parse(Data(json.utf8))
        XCTAssertEqual(list.name, "Prueba")
        XCTAssertEqual(list.source, "Aquí")
        // La entrada sin artista se descarta.
        XCTAssertEqual(list.songs.map(\.title), ["Primera", "Segunda"])
        XCTAssertEqual(list.songs[1].artists, ["Dos", "Tres"])
        XCTAssertEqual(list.songs[1].link, "https://youtu.be/abcdefghijk")
        XCTAssertThrowsError(try ListImport.parse(Data("{}".utf8)))
    }

    func testImportListMatchesLibrary() {
        let songs = [song(1, tag: 1, artist: 7), song(2, tag: 1, artist: 8)]
        // Mismo título sin importar mayúsculas, acentos ni notas entre paréntesis; el artista debe coincidir.
        let hit = ListImport.findInLibrary(.init(artists: ["ARTISTA 7"], title: "canción 1 (En vivo)"), songs: songs)
        XCTAssertEqual(hit?.id, 1)
        XCTAssertNil(ListImport.findInLibrary(.init(artists: ["Otro"], title: "Canción 1"), songs: songs))
        XCTAssertNil(ListImport.findInLibrary(.init(artists: ["Artista 7"], title: "Otra canción"), songs: songs))
    }

    func testImportListComparesWithTolerance() {
        // Apóstrofos, tildes y espacios no cuentan.
        XCTAssertTrue(ListImport.sameTitle("Vamonos Pal Monte", "Vámonos Pa'l Monte"))
        XCTAssertTrue(ListImport.sameTitle("Tocala", "Tócala"))
        XCTAssertTrue(ListImport.sameTitle("Barranquilla Arrebatao", "Barranquilla Arrebatado"))
        // Títulos distintos, aunque se parezcan o compartan palabras.
        XCTAssertFalse(ListImport.sameTitle("Amor", "Amar"))
        XCTAssertFalse(ListImport.sameTitle("Puerto Rico", "Puerto Plata"))
        // Lo encontrado puede traer añadidos.
        XCTAssertTrue(ListImport.titleFits("Indestructible", "Indestructible (Remastered 2019)"))
        XCTAssertTrue(ListImport.isConfident(.init(artists: ["Ray Barretto"], title: "Indestructible"), title: "Indestructible", author: "Ray Barretto & New World Spirit"))
        XCTAssertFalse(ListImport.isConfident(.init(artists: ["Ray Barretto"], title: "Indestructible"), title: "Indestructible", author: "Otro Grupo"))
    }

    func testSpotifyLinksAndEmbedPage() {
        XCTAssertEqual(SpotifyList.reference(from: "https://open.spotify.com/playlist/6uE2aDNkBUBCkGBe1Ryfx9?si=abc")?.id, "6uE2aDNkBUBCkGBe1Ryfx9")
        XCTAssertEqual(SpotifyList.reference(from: "https://open.spotify.com/intl-es/album/6uE2aDNkBUBCkGBe1Ryfx9")?.kind, "album")
        XCTAssertEqual(SpotifyList.reference(from: "spotify:playlist:6uE2aDNkBUBCkGBe1Ryfx9")?.kind, "playlist")
        XCTAssertNil(SpotifyList.reference(from: "https://open.spotify.com/track/6uE2aDNkBUBCkGBe1Ryfx9"))
        XCTAssertNil(SpotifyList.reference(from: "https://music.youtube.com/playlist?list=PL123"))

        let page = #"""
        <html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{
        "type":"playlist","name":"Lista de prueba\n, 🔥","trackList":[
        {"title":"Primera","subtitle":"Uno,\u00a0Dos"},{"title":"Segunda","subtitle":"Tres"},{"title":"","subtitle":"Nadie"}]}}}}}}</script></html>
        """#
        let list = SpotifyList.parseEmbed(html: page)
        XCTAssertEqual(list?.name, "Lista de prueba")
        XCTAssertEqual(list?.songs.map(\.title), ["Primera", "Segunda"])
        XCTAssertEqual(list?.songs.first?.artists, ["Uno", "Dos"])
        XCTAssertNil(SpotifyList.parseEmbed(html: "<html></html>"))
    }

    func testTitleStyleKeepsProperNounsAndAcronyms() {
        let proper = ["kalalu": "Kalalú", "juan": "Juan", "gonzalez": "Gonzalez", "mccoy": "McCoy"]
        XCTAssertEqual(TitleCase.format("Del Monte Para Allá", proper: proper), "Del monte para allá")
        XCTAssertEqual(TitleCase.format("CALI PACHANGUERO", proper: proper), "Cali pachanguero")
        XCTAssertEqual(TitleCase.format("madame kalalu", proper: proper), "Madame Kalalu")
        XCTAssertEqual(TitleCase.format("El Hijo De Juan Gonzalez", proper: proper), "El hijo de Juan Gonzalez")
        // Signos y paréntesis se conservan; las siglas también, salvo que todo el título venga en mayúsculas.
        XCTAssertEqual(TitleCase.format("Que Será (Mi China)", proper: proper), "Que será (mi china)")
        XCTAssertEqual(TitleCase.format("Fiesta Con DJ Mccoy", proper: proper), "Fiesta con DJ McCoy")
        XCTAssertEqual(TitleCase.format("ABCD", proper: [:]), "ABCD")
        XCTAssertEqual(TitleCase.format("INDESTRUCTIBLE", proper: [:]), "Indestructible")
        XCTAssertEqual(TitleCase.format("Canta ABCD", proper: [:]), "Canta ABCD")
        // Un título ya correcto no cambia.
        XCTAssertEqual(TitleCase.format("El hijo de Juan Gonzalez", proper: proper), "El hijo de Juan Gonzalez")
    }

    func testTitleStyleHandlesAmbiguousWordsWithPhrases() {
        // «Pueblo» solo es nombre propio junto a «Pablo».
        let proper = ["pablo pueblo": "Pablo Pueblo"]
        XCTAssertEqual(TitleCase.format("Pablo Pueblo", proper: proper), "Pablo Pueblo")
        XCTAssertEqual(TitleCase.format("La Historia De Pablo Pueblo", proper: proper), "La historia de Pablo Pueblo")
        XCTAssertEqual(TitleCase.format("Calma Pueblo", proper: proper), "Calma pueblo")
        XCTAssertEqual(TitleCase.format("Pueblo Latino", proper: proper), "Pueblo latino")
    }

    func testTitleStyleLearnsFromGoodTitles() {
        let learned = TitleCase.learn(from: ["Madame Kalalú se fue", "Todas Las Palabras Con Mayúscula", "Cali pachanguero", "La murga de Panamá"])
        // Solo aprende de títulos donde otras palabras van en minúscula.
        XCTAssertEqual(learned["kalalu"], "Kalalú")
        XCTAssertEqual(learned["panama"], "Panamá")
        XCTAssertNil(learned["palabras"])
        XCTAssertNil(learned["pachanguero"])
    }

    func testPlaylistLinksAcceptCuratedYouTubeMusicLists() {
        // Playlists normales y álbumes.
        XCTAssertEqual(DownloadManager.playlistID(from: "https://music.youtube.com/playlist?list=PL1234567890"), "PL1234567890")
        XCTAssertEqual(DownloadManager.playlistID(from: "https://music.youtube.com/playlist?list=OLAK5uy_abc"), "OLAK5uy_abc")
        // Las que publica YouTube Music empiezan por RDCLAK y tienen contenido fijo.
        XCTAssertEqual(DownloadManager.playlistID(from: "https://music.youtube.com/playlist?list=RDCLAK5uy_abc"), "RDCLAK5uy_abc")
        // Las mezclas automáticas no se pueden descargar como lista.
        XCTAssertNil(DownloadManager.playlistID(from: "https://www.youtube.com/watch?v=abcdefghijk&list=RDabcdefghijk"))
        XCTAssertNil(DownloadManager.playlistID(from: "https://music.youtube.com/watch?v=abcdefghijk&list=RDAMVMabcdefghijk"))
    }

    func testSharedSongRoundTrip() throws {
        let original = SharedSong(videoID: "abcdefghijk", title: "Una canción", artists: ["Uno", "Dos"], cantante: "Alguien", compositor: nil,
                                  tags: ["salsa", "navidad"], start: 12.5, end: 200, speed: -3, noCrossfade: true, noCrossfadeIn: true, note: "Empieza suave")
        XCTAssertEqual(try SharedSong.decode(original.encoded()), original)
        XCTAssertEqual(original.fileName, "Una canción - Uno, Dos.salsamania")

        // Con lo mínimo, el resto toma sus valores por defecto.
        let minimal = try SharedSong.decode(Data(#"{"salsamania":1,"video":"abcdefghijk","titulo":"Sola"}"#.utf8))
        XCTAssertEqual(minimal.artists, [])
        XCTAssertEqual(minimal.speed, 0)
        XCTAssertFalse(minimal.noCrossfadeIn)
        XCTAssertNil(minimal.start)

        // Lo que no es una ficha, está incompleto o viene de una versión más nueva se rechaza.
        XCTAssertThrowsError(try SharedSong.decode(Data(#"{"video":"abcdefghijk","titulo":"Sin marca"}"#.utf8)))
        XCTAssertThrowsError(try SharedSong.decode(Data(#"{"salsamania":1,"video":"corto","titulo":"Mal vídeo"}"#.utf8)))
        XCTAssertThrowsError(try SharedSong.decode(Data(#"{"salsamania":99,"video":"abcdefghijk","titulo":"Del futuro"}"#.utf8)))
    }

    func testSharedEffectRoundTrip() throws {
        // Tarjeta: lleva el vídeo y el recorte, con un prefijo que no se confunde con el de una canción.
        let card = SharedEffect(name: "Aplausos ñ", emoji: "👏", volume: 0.8, video: "abcdefghijk", start: 1.25, end: 4.5)
        let text = card.cardPayload()
        XCTAssertTrue(text.allSatisfy(\.isASCII))
        XCTAssertEqual(SharedEffect(cardPayload: text), card)
        XCTAssertNil(SharedSong(cardPayload: text))
        XCTAssertNil(SharedEffect(cardPayload: SharedSong(videoID: "abcdefghijk", title: "Canción", artists: []).cardPayload()))

        // Archivo: lleva el sonido dentro; el de una canción no se toma por un efecto.
        let file = SharedEffect(name: "Bocina", emoji: "B", volume: 0.5, audio: Data([1, 2, 3]))
        XCTAssertEqual(try SharedEffect.decodeFile(file.encodedFile()), file)
        XCTAssertNil(try SharedEffect.decodeFile(SharedSong(videoID: "abcdefghijk", title: "Canción", artists: []).encoded()))
        XCTAssertThrowsError(try SharedEffect.decodeFile(Data(#"{"salsamania":1,"tipo":"efecto","nombre":"Sin sonido"}"#.utf8)))
    }

    func testSongCardPayloadRoundTrip() {
        let original = SharedSong(videoID: "abcdefghijk", title: "Canción con tildes", artists: ["Uno", "Dos"], cantante: "Alguien",
                                  tags: ["salsa"], start: 12.5, end: 200, speed: -3, noCrossfade: true, noCrossfadeIn: true, note: "No viaja en la tarjeta")
        let text = original.cardPayload()
        // Solo caracteres simples, y corto: el QR debe tener pocos módulos.
        XCTAssertTrue(text.hasPrefix("salsamania:"))
        XCTAssertTrue(text.allSatisfy(\.isASCII))
        XCTAssertLessThan(text.count, 320)
        var expected = original
        expected.note = nil
        XCTAssertEqual(SharedSong(cardPayload: text), expected)
        // Un QR cualquiera no se toma por una tarjeta.
        XCTAssertNil(SharedSong(cardPayload: "https://ejemplo.com"))
        XCTAssertNil(SharedSong(cardPayload: "salsamania:no-es-base64"))
    }

    func testFilterRejectsSongsWithATag() {
        // Tres canciones: solo etiqueta 1, etiquetas 1 y 2, y solo etiqueta 2.
        var both = song(2, tag: 1, artist: 1)
        both.tags.append(Tag(id: 2, name: "tag2"))
        let songs = [song(1, tag: 1, artist: 1), both, song(3, tag: 2, artist: 1)]
        func run(tags: Set<Int64>, rejected: Set<Int64>) -> [Int64] {
            Library.filter(songs, artistIDs: [1], allArtists: true, artistMode: .any, tagIDs: tags, allTags: false, tagMode: .any,
                           includeUntagged: false, rejectedTagIDs: rejected, query: "") { $0.searchKey }.map(\.id)
        }
        // Marcar solo la 1 incluye también la que además tiene la 2.
        XCTAssertEqual(run(tags: [1], rejected: []), [1, 2])
        // Con la 2 en «sin», queda solo la que tiene la 1 y no la 2.
        XCTAssertEqual(run(tags: [1], rejected: [2]), [1])
    }

    func testTempoSyncFactor() {
        XCTAssertEqual(Mixer.tempoSyncFactor(outgoing: 100, incoming: 96), 100.0 / 96.0, accuracy: 0.0001)
        // Tempo detectado al doble: se compara con la mitad.
        XCTAssertEqual(Mixer.tempoSyncFactor(outgoing: 95, incoming: 184), 190.0 / 184.0, accuracy: 0.0001)
        // Demasiada diferencia: no se toca la velocidad.
        XCTAssertEqual(Mixer.tempoSyncFactor(outgoing: 100, incoming: 125), 1)
        XCTAssertEqual(Mixer.tempoSyncFactor(outgoing: 0, incoming: 100), 1)
    }

    /// Tono de 997 Hz por los dos canales, seguido de silencio si se pide.
    private func loudnessOfTone(amplitude: Float, rate: Double, seconds: Double, silence: Double = 0, mono: Bool = false) -> Double? {
        let frames = Int(rate * seconds), total = frames + Int(rate * silence)
        var samples = [Float](repeating: 0, count: total)
        for i in 0..<frames { samples[i] = amplitude * Float(sin(2 * Double.pi * 997 * Double(i) / rate)) }
        var meter = Loudness.Meter(rate: rate, channels: mono ? 1 : 2)
        samples.withUnsafeMutableBufferPointer { buffer in
            var channels: [UnsafeMutablePointer<Float>] = Array(repeating: buffer.baseAddress!, count: mono ? 1 : 2)
            // Por trozos de tamaño irregular, como llegan al leer un archivo.
            var offset = 0
            while offset < total {
                let take = min(7001, total - offset)
                var shifted = channels.map { $0 + offset }
                shifted.withUnsafeMutableBufferPointer { meter.add(UnsafePointer($0.baseAddress!), frames: take) }
                offset += take
            }
            channels.removeAll()
        }
        return meter.integrated()
    }

    func testLoudnessOfReferenceTone() throws {
        // Un tono a −20 dB por los dos canales mide −20 LUFS, a cualquier frecuencia de muestreo.
        XCTAssertEqual(try XCTUnwrap(loudnessOfTone(amplitude: 0.1, rate: 44100, seconds: 5)), -20, accuracy: 0.2)
        XCTAssertEqual(try XCTUnwrap(loudnessOfTone(amplitude: 0.1, rate: 48000, seconds: 5)), -20, accuracy: 0.2)
        // El doble de amplitud son 6 dB más.
        XCTAssertEqual(try XCTUnwrap(loudnessOfTone(amplitude: 0.2, rate: 44100, seconds: 5)), -14, accuracy: 0.2)
        // Un archivo mono suena por los dos altavoces: mide lo mismo.
        XCTAssertEqual(try XCTUnwrap(loudnessOfTone(amplitude: 0.1, rate: 44100, seconds: 5, mono: true)), -20, accuracy: 0.2)
        // El silencio no cuenta: una canción con un final callado mide lo mismo.
        XCTAssertEqual(try XCTUnwrap(loudnessOfTone(amplitude: 0.1, rate: 44100, seconds: 5, silence: 10)), -20, accuracy: 0.2)
        XCTAssertNil(loudnessOfTone(amplitude: 0, rate: 44100, seconds: 5))
    }

    func testLoudnessGain() {
        XCTAssertEqual(Loudness.gainDB(for: nil), 0)
        XCTAssertEqual(Loudness.gainDB(for: Loudness.target), 0)
        // Una canción fuerte baja y una suave sube, lo justo para llegar al nivel común.
        XCTAssertEqual(Loudness.gainDB(for: Loudness.target + 4), -4, accuracy: 0.001)
        XCTAssertEqual(Loudness.gainDB(for: Loudness.target - 4), 4, accuracy: 0.001)
        // Con tope en los dos sentidos.
        XCTAssertEqual(Loudness.gainDB(for: -60), Loudness.maxBoost)
        XCTAssertEqual(Loudness.gainDB(for: 5), -Loudness.maxCut)
    }

    func testKeyFromChromaAndCamelot() {
        // Acorde de Do mayor muy marcado (Do, Mi, Sol) con algo de las demás notas de su escala.
        var chroma = [Double](repeating: 0.2, count: 12)
        for (note, weight) in [(0, 5.0), (4, 3.5), (7, 4.0), (2, 1.5), (5, 1.5), (9, 1.5), (11, 1.0)] { chroma[note] = weight }
        XCTAssertEqual(TrackAnalysis.key(fromChroma: chroma), "C")
        XCTAssertEqual(TrackAnalysis.camelot(for: "C"), "8B")
        XCTAssertEqual(TrackAnalysis.camelot(for: "Am"), "8A")
        XCTAssertTrue(TrackAnalysis.keysAreCompatible("C", "Am"))
        XCTAssertTrue(TrackAnalysis.keysAreCompatible("C", "G"))
        XCTAssertTrue(TrackAnalysis.keysAreCompatible("B", "E"))
        XCTAssertFalse(TrackAnalysis.keysAreCompatible("C", "F#"))
    }

    func testBPMOfSyntheticClickTrack() {
        // Pulsos cortos a 120 por minuto durante 40 s, a 11025 Hz.
        let rate = 11025.0
        var samples = [Float](repeating: 0, count: Int(rate * 40))
        let period = Int(rate * 0.5)
        var position = 0
        while position + 200 < samples.count {
            for i in 0..<200 { samples[position + i] = sin(Float(i) * 0.6) * (1 - Float(i) / 200) }
            position += period
        }
        let bpm = TrackAnalysis.estimateBPM(samples: samples, rate: rate)
        XCTAssertNotNil(bpm)
        XCTAssertEqual(bpm ?? 0, 120, accuracy: 1.5)
    }
}

final class PlaylistDownloadTests: XCTestCase {
    func testPlaylistIDFromLinks() {
        XCTAssertEqual(DownloadManager.playlistID(from: "https://music.youtube.com/playlist?list=PLabc123"), "PLabc123")
        XCTAssertEqual(DownloadManager.playlistID(from: "https://www.youtube.com/watch?v=tdS3ijuqxW4&list=PLxyz"), "PLxyz")
        XCTAssertNil(DownloadManager.playlistID(from: "https://www.youtube.com/watch?v=tdS3ijuqxW4"))
        XCTAssertNil(DownloadManager.playlistID(from: "https://example.com/playlist?list=PLabc"))
        XCTAssertNil(DownloadManager.playlistID(from: "https://music.youtube.com/watch?v=tdS3ijuqxW4&list=RDAMVMtdS3ijuqxW4"))
    }

    func testParsePlaylistSkipsUnavailableAndDuplicates() {
        let json = """
        {"title": "Fiesta", "entries": [
          {"id": "aaaaaaaaaaa", "title": "primera canción", "uploader": "Grupo Niche - Topic", "duration": 245.0},
          {"id": "bbbbbbbbbbb", "title": "[Private video]"},
          {"id": "aaaaaaaaaaa", "title": "primera canción", "uploader": "Grupo Niche"},
          {"id": "ccccccccccc", "title": "Otra", "channel": "Joe Arroyo", "duration": 180},
          {"id": "corto", "title": "Id inválido"}
        ]}
        """
        let parsed = DownloadManager.parsePlaylist(json: Data(json.utf8))
        XCTAssertEqual(parsed?.title, "Fiesta")
        XCTAssertEqual(parsed?.entries.map(\.id), ["aaaaaaaaaaa", "ccccccccccc"])
        XCTAssertEqual(parsed?.entries.first?.title, "Primera canción")
        XCTAssertEqual(parsed?.entries.first?.seconds, 245)
        XCTAssertEqual(parsed?.entries.last?.uploader, "Joe Arroyo")
        XCTAssertNil(DownloadManager.parsePlaylist(json: Data("no es json".utf8)))
    }

    func testDownloadedSongKeepsPlaylistOrder() {
        let order = ["a", "b", "c", "d"]
        let ids: [String: Int64] = ["a": 1, "b": 2, "c": 3, "d": 4]
        let lookup: (String) -> Int64? = { ids[$0] }
        // Llegan desordenadas: c, a, d, b.
        var list = DownloadManager.placing(3, videoID: "c", order: order, in: [], songIDFor: lookup)
        list = DownloadManager.placing(1, videoID: "a", order: order, in: list, songIDFor: lookup)
        list = DownloadManager.placing(4, videoID: "d", order: order, in: list, songIDFor: lookup)
        list = DownloadManager.placing(2, videoID: "b", order: order, in: list, songIDFor: lookup)
        XCTAssertEqual(list, [1, 2, 3, 4])
        // Una playlist que ya tenía otras canciones las conserva delante.
        XCTAssertEqual(DownloadManager.placing(2, videoID: "b", order: order, in: [9, 8], songIDFor: lookup), [9, 8, 2])
        XCTAssertEqual(DownloadManager.placing(1, videoID: "a", order: order, in: [9, 8, 2], songIDFor: lookup), [9, 8, 1, 2])
        // Sin duplicar.
        XCTAssertEqual(DownloadManager.placing(2, videoID: "b", order: order, in: [1, 2], songIDFor: lookup), [1, 2])
    }
}

final class PlaylistEditingTests: XCTestCase {
    func testMoving() {
        let list = ["a", "b", "c", "d"]
        XCTAssertEqual(PlaylistEditing.moving(list, from: 0, to: 4), ["b", "c", "d", "a"])
        XCTAssertEqual(PlaylistEditing.moving(list, from: 3, to: 0), ["d", "a", "b", "c"])
        XCTAssertEqual(PlaylistEditing.moving(list, from: 1, to: 3), ["a", "c", "b", "d"])
        // Soltar justo encima o justo debajo de sí misma no cambia nada.
        XCTAssertEqual(PlaylistEditing.moving(list, from: 1, to: 1), list)
        XCTAssertEqual(PlaylistEditing.moving(list, from: 1, to: 2), list)
        XCTAssertEqual(PlaylistEditing.moving(list, from: 9, to: 0), list)
    }

    func testDropIndex() {
        XCTAssertEqual(PlaylistEditing.dropIndex(from: 2, translation: 36, rowHeight: 36, count: 5), 4)
        XCTAssertEqual(PlaylistEditing.dropIndex(from: 2, translation: -36, rowHeight: 36, count: 5), 1)
        XCTAssertEqual(PlaylistEditing.dropIndex(from: 0, translation: -500, rowHeight: 36, count: 5), 0)
        XCTAssertEqual(PlaylistEditing.dropIndex(from: 4, translation: 500, rowHeight: 36, count: 5), 5)
    }

    func testFoldIgnoresAccentsAndCase() {
        XCTAssertTrue(PlaylistEditing.fold("La Rebelión").contains("rebelion"))
    }

    // MARK: - Control remoto

    func testHTTPParseWaitsForTheWholeRequest() {
        let text = "POST /clave/api/cmd HTTP/1.1\r\nContent-Length: 5\r\nHost: mac.local\r\n\r\nhola"
        guard case .incomplete = HTTPParse.parse(Data(text.utf8)) else { return XCTFail("faltaba un byte del cuerpo") }
        guard case .request(let request, let consumed) = HTTPParse.parse(Data((text + "!GET").utf8)) else { return XCTFail("petición completa") }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/clave/api/cmd")
        XCTAssertEqual(request.headers["host"], "mac.local")
        XCTAssertEqual(String(data: request.body, encoding: .utf8), "hola!")
        XCTAssertEqual(consumed, text.utf8.count + 1)
    }

    func testHTTPParseRejectsPathsThatLeaveTheFolder() {
        guard case .invalid = HTTPParse.parse(Data("GET /clave/%2e%2e/x HTTP/1.1\r\n\r\n".utf8)) else { return XCTFail("debía rechazarse") }
        guard case .request(let request, _) = HTTPParse.parse(Data("GET /clave/cover/a%20b?x=1 HTTP/1.1\r\n\r\n".utf8)) else { return XCTFail("válida") }
        XCTAssertEqual(request.path, "/clave/cover/a b")
    }

    func testByteRange() {
        XCTAssertEqual(HTTPParse.byteRange("bytes=0-1", size: 100), 0..<2)
        XCTAssertEqual(HTTPParse.byteRange("bytes=10-", size: 100), 10..<100)
        XCTAssertEqual(HTTPParse.byteRange("bytes=-20", size: 100), 80..<100)
        XCTAssertEqual(HTTPParse.byteRange("bytes=90-500", size: 100), 90..<100)
        XCTAssertNil(HTTPParse.byteRange("bytes=100-", size: 100))
        XCTAssertNil(HTTPParse.byteRange("bytes=0-1,5-6", size: 100))
    }

    // MARK: - Editor de marcas

    func testWaveViewportZoomKeepsAnchor() {
        var view = WaveViewport()
        view.resize(width: 1000, duration: 200)
        XCTAssertTrue(view.fitted)
        XCTAssertEqual(view.scale, 5, accuracy: 1e-9)
        let anchor = view.seconds(x: 600)
        view.zoom(by: 4, anchorX: 600)
        XCTAssertEqual(view.seconds(x: 600), anchor, accuracy: 1e-6)
        XCTAssertFalse(view.fitted)
        view.zoom(by: 1000, anchorX: 600)
        XCTAssertEqual(view.scale, WaveViewport.maxScale)
        view.pan(byPixels: 1e9)
        XCTAssertEqual(view.offset + view.visible, 200, accuracy: 1e-6)
        view.pan(byPixels: -1e9)
        XCTAssertEqual(view.offset, 0)
        view.zoom(by: 1e-9, anchorX: 0)
        XCTAssertTrue(view.fitted)
    }

    func testWaveViewportFollowsOnlyVisibleCursor() {
        var view = WaveViewport()
        view.resize(width: 500, duration: 200)
        view.setZoomLevel(0.5, anchorX: 250)
        XCTAssertEqual(view.zoomLevel, 0.5, accuracy: 1e-9)
        view.center(on: 100)
        let before = view.offset
        view.follow(from: 0, to: 0.1)
        XCTAssertEqual(view.offset, before)
        view.follow(from: view.seconds(x: 400), to: view.seconds(x: 470))
        XCTAssertGreaterThan(view.offset, before)
    }

    func testWaveDetailRange() {
        let detail = WaveDetail(rate: 10, mins: [-0.1, -0.5, -0.2, 0], maxs: [0.2, 0.3, 0.9, 0])
        let range = detail.range(from: 0.1, to: 0.3)
        XCTAssertEqual(range.min, -0.5)
        XCTAssertEqual(range.max, 0.9)
        XCTAssertEqual(WaveViewport.tickLabel(61.25, step: 0.05), "1:01.25")
        XCTAssertEqual(WaveViewport.tickStep(scale: 5), 30)
        XCTAssertEqual(detail.peaks(perSecond: 5), [0.5, 0.9])
    }
}

final class ShortcutTests: XCTestCase {
    private let keys: [UInt16: PlaybackKey] = [6: .slower, 7: .faster, 8: .resetSpeed, 12: .mute, 13: .back, 14: .forward, 15: .restart]

    func testPlaybackKeys() {
        for (code, key) in keys {
            XCTAssertEqual(PlaybackKey(keyCode: code, flags: []), key)
            XCTAssertEqual(PlaybackKey(keyCode: code, flags: .capsLock), key)
        }
    }

    /// ⌘Q, ⌘W, ⌘C, ⌘X, ⌘Z… conservan su función.
    func testModifiersAreIgnored() {
        for code in keys.keys {
            for flags: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
                XCTAssertNil(PlaybackKey(keyCode: code, flags: flags))
            }
        }
    }

    /// No chocan con las teclas que ya tenían uso: V, B, A, I, O, espacio, Esc, flechas, Supr y los efectos.
    func testNoConflictWithOtherKeys() {
        let used: Set<UInt16> = Set([9, 11, 0, 34, 31, 49, 53, 123, 124, 125, 126, 51, 117]).union(KeyboardMonitor.effectIndex.keys)
        XCTAssertTrue(used.isDisjoint(with: keys.keys))
        for code in used { XCTAssertNil(PlaybackKey(keyCode: code, flags: [])) }
    }
}
