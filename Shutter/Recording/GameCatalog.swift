import Foundation

struct KnownGame: Sendable {
    let name: String
    /// App bundle file names, lowercased.
    let apps: [String]
    /// Path of the game's artwork on Discord's image server.
    let art: String?

    init(_ name: String, apps: [String] = [], art: String?) {
        self.name = name
        self.apps = apps
        self.art = art
    }

    var artURL: String? { art.map { "https://cdn.discordapp.com/app-icons/\($0).png?size=512" } }
}

/// Games recognized by name. App names and artwork come from Discord's public list of detectable
/// games. Entries without app names are found through their Steam folder and listed for their art.
enum GameCatalog {
    static func game(named name: String) -> KnownGame? {
        byName[name.lowercased()]
    }

    static func game(at url: URL) -> KnownGame? {
        byApp[url.lastPathComponent.lowercased()]
    }

    /// Steam installs each game in a folder named after it, which beats names like "hl2_osx".
    static func steamTitle(for path: String) -> String? {
        guard let range = path.range(of: "/steamapps/common/") else { return nil }
        let folder = path[range.upperBound...].prefix { $0 != "/" }
        guard !folder.isEmpty else { return nil }
        return game(named: String(folder))?.name ?? String(folder)
    }

    /// Minecraft: Java Edition runs as a bare `java` process whichever launcher started it.
    static func isMinecraft(arguments: [String]) -> Bool {
        let mainClasses = ["net.minecraft.", "net.fabricmc.loader", "cpw.mods.", "org.quiltmc.loader",
                           "com.moonsworth.lunar", "org.prismlauncher.EntryPoint", "org.multimc.EntryPoint"]
        return arguments.contains { arg in mainClasses.contains(where: arg.hasPrefix) }
            || (arguments.contains("--gameDir") && arguments.contains("--assetsDir"))
    }

    private static let byName = Dictionary(all.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    private static let byApp = Dictionary(all.flatMap { g in g.apps.map { ($0, g) } }, uniquingKeysWith: { a, _ in a })

    static let all: [KnownGame] = [
        KnownGame("Roblox", apps: ["roblox.app", "robloxplayer.app"], art: "363445589247131668/82f092687242e81976b955927df9cd24"),
        KnownGame("Minecraft", apps: [], art: "1402418491272986635/2975c144dc7e00ecf57018a4af98b1eb"),
        KnownGame("League of Legends", apps: ["league of legends.app", "leagueoflegends.app", "leagueclient.app"], art: "1402418696126992445/7c99428541032ac02ec6981d88b78fb7"),
        KnownGame("Teamfight Tactics", apps: [], art: "1549082450502623313/1e0350be825cdaad980442fe4437fe6f"),
        KnownGame("VALORANT", apps: [], art: "700136079562375258/11f81959f4fdd76ca6c39c59eac256c1"),
        KnownGame("Fortnite", apps: ["fortniteclient-mac-shipping.app", "fortnite.app"], art: "1402418703554842694/c1864b38910c209afd5bf6423b672022"),
        KnownGame("World of Warcraft", apps: ["world of warcraft.app"], art: "356875762940379136/52a7ab86855bd1f28cb0871daecef1ee"),
        KnownGame("Hearthstone", apps: ["hearthstone.app"], art: "356875890958925834/f78de57f885d46e66e6bc427f5f47332"),
        KnownGame("Heroes of the Storm", apps: ["heroes.app"], art: "356878860190613504/ac7e8b44935ef2c714f221e88b4e348f"),
        KnownGame("Diablo III", apps: ["diablo iii.app"], art: "358425751197974528/606edce2b0748dd0a64dd15749dab341"),
        KnownGame("StarCraft II", apps: ["sc2.app"], art: "358425800766128128/a3a95050e47c11a9f5621bef1d55a23b"),
        KnownGame("Warcraft III", apps: ["warcraft iii.app"], art: "424719708785344525/81e7787e529537fc1b761d81fa253250"),
        KnownGame("Dota 2", apps: ["dota_osx.app", "dota2.app"], art: "356875988589740042/6b4b3fa4c83555d3008de69d33a60588"),
        KnownGame("osu!", apps: ["osu!.app"], art: "1402418239342120960/ea86f6c52576847a7cb81f1c1faa18a3"),
        KnownGame("Terraria", apps: ["terraria.app"], art: "1402418344912752671/4c3c185abc0dfb4cb1ec5612de4d7366"),
        KnownGame("Factorio", apps: ["factorio.app"], art: "358422126602223616/7624a1d91d9828ed2f2dc3510bbe09e6"),
        KnownGame("RuneScape", apps: ["runescape.app"], art: "357606832899883008/9de26c44d9150e637b468a4ba65b59bb"),
        KnownGame("RuneLite", apps: ["runelite.app"], art: "1162151882039504916/3f6589f21e7b6948f57c491744cfdf42"),
        KnownGame("The Sims 4", apps: ["the sims 4.app"], art: "359509007423242240/06273f5ee526b4ee9bd35ec60d707582"),
        KnownGame("Final Fantasy XIV", apps: ["final fantasy xiv.app", "final fantasy xiv online.app"], art: "356889262362329098/d1149150b90a6c86c694787bfb25325b"),
        KnownGame("EVE Online", apps: ["eve online.app"], art: "363413402300710912/abde98904ef27ff1982ae8efffbf2069"),
        KnownGame("Albion Online", apps: ["albion-online.app"], art: "496526645671231488/d02f9a9e52c633a16ca27750eaa08553"),
        KnownGame("MapleStory", apps: ["maplestory.app"], art: "359510095811444736/13daa5cccd491f6929784832d1133e3e"),
        KnownGame("Magic: The Gathering Arena", apps: ["mtga.app"], art: "505142532297064468/14f840c71aa7eb3ba73cf0c606b1594f"),
        KnownGame("Brawlhalla", apps: ["brawlhalla.app"], art: "356944273133928458/635721ef4940b790623761863e13afb0"),
        KnownGame("Wuthering Waves", apps: ["wuthering waves.app", "wutheringwaves.app"], art: "1247227126416146462/1e7d7e9ca69ea0951467994c581f70f5"),
        KnownGame("Bloons TD 6", apps: ["bloonstd6.app"], art: "1402418571715543120/a0a565c547795c027b82f58c4a391c43"),
        KnownGame("Hollow Knight: Silksong", apps: ["hollow knight silksong.app"], art: "1413176957381771337/be0d6b8a18a1e177dafc5d8b0e8fde7e"),
        KnownGame("Undertale", apps: ["undertale.app"], art: "363409849859571722/99ec17659fe44ba31ab007b85fd2454c"),
        KnownGame("Starbound", apps: ["starbound.app"], art: "1402416810229497917/3d4cd654db31681e44a5c8fbbb40713f"),
        KnownGame("Shovel Knight", apps: ["shovelknight.app"], art: "425441726736629760/16e0044c533a8a0fb0a57d6d236fea59"),
        KnownGame("Hollow Knight", art: "363431029484027904/b7f2b032a4f5f84e9520dff2f3fe27bb"),
        KnownGame("Hades", art: "1402418342127472751/88f408a5a858b71d27091722deedb256"),
        KnownGame("Hades II", art: "1237101681695522867/e8aaa81a90f8c36e88014722906884b6"),
        KnownGame("Stardew Valley", art: "359509387670192128/1e84012079d438b46bbb3c3bf2a409bb"),
        KnownGame("Geometry Dash", art: "356942674672091136/67f35d9429ee338d6f2824163c1b773d"),
        KnownGame("Among Us", art: "1402418440685486130/e6cf30ebdaf6e657f636f391b29f06f8"),
        KnownGame("Genshin Impact", art: "762434991303950386/0a7cc00267310bf4afdd78b175a7aeea"),
        KnownGame("Counter-Strike 2", art: "1158877933042143272/558f5a26ecb3b17c3dea3d15c1df537a"),
        KnownGame("Celeste", art: "1402416901551816837/59b1eb2e473f6ab7a68d3f593565b190"),
        KnownGame("Cuphead", art: "363430002181668864/e473174ecd2bf29d56541591ed2d8c31"),
        KnownGame("No Man's Sky", art: "443159611479031808/a13ad44b102c5bb9ec91a72ec9c93099"),
        KnownGame("Rust", art: "1402418594532298837/9ab7e18473429b016307b867e6c924a4"),
        KnownGame("Slay the Spire", art: "1402418606364688549/5c9cdfe6a46f49ee5f2a3c134d62902b"),
        KnownGame("Balatro", art: "1209665818464358430/4078e9124dd31d6310ed609289c55a25"),
        KnownGame("RimWorld", art: "363413465584500737/861d3eae85e0c0536588aeef94d9d5b8"),
        KnownGame("Garry's Mod", art: "356879032584896512/ade1008d735a1a134693b15ce02d79a8"),
        KnownGame("Team Fortress 2", art: "356888577310851072/f903d1168b9f975761f53b91e1a20b26"),
        KnownGame("Portal 2", art: "359508941782122496/80c416fd6e0d3104e5eab72f9077d72d"),
        KnownGame("Left 4 Dead 2", art: "356954277803065354/0a542ebb0544c5427f24deb3c67fcc99"),
        KnownGame("Cyberpunk 2077", art: "787443973538971748/023b9ec72cd60e31e25bca878c77984a"),
        KnownGame("Don't Starve Together", art: "359508004078616586/b509a5d03676eace70e0a91a8a4dca89"),
        KnownGame("Europa Universalis IV", art: "363409417632481280/79893ca103b029442f0ef3938aac5696"),
        KnownGame("Subnautica", art: "1402418337052622949/a6af0d56d783dbb61028759bdcaf3886"),
        KnownGame("Valheim", art: "1124358970618953818/93ac3b8489a031b721995a99102c73f1"),
        KnownGame("Disco Elysium", art: "876570707306381342/30831af3ba88252db9c924de9825c375"),
        KnownGame("Resident Evil 4", art: "1129504209226711190/04af3dfe1a9c84cbafee658228465adb"),
        KnownGame("Palworld", art: "1197827812623650866/f2039761488809de552d44ebc6739ffe"),
    ]
}
