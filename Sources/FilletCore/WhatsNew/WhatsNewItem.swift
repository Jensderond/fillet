/// Something new, as the What's New notice shows it.
public struct WhatsNewItem: Identifiable, Equatable, Sendable {
    /// A way to try it, from the notice.
    public enum Action: Equatable, Sendable {
        /// Opens a copy of this design (`App/Resources/Examples/<name>.fillet`) as a new one.
        case openExample(String)
        /// Copies the command that puts `fillet` on the PATH, to paste in Terminal.
        case copySetupCommand
    }

    public let id: String
    /// The release it came out in.
    public let version: Version
    public let platforms: Set<WhatsNew.Platform>
    public let title: String
    /// One or two plain sentences, in the words of the app and the guide.
    public let text: String
    /// An image in the app's asset catalogue, see-through: the notice puts it on engineering paper.
    public let picture: String
    /// The picture in words, for VoiceOver.
    public let pictureDescription: String
    public let action: Action
    /// The page of the guide about it, as in `site/src/content/guides/<guide>.mdx`.
    public let guide: String
    /// The heading on that page to start at, as its link has it: `my-print-keeps-falling-over`. Nil for the top.
    public let section: String?

    public init(id: String, version: Version, platforms: Set<WhatsNew.Platform> = [.iPad, .mac], title: String, text: String,
                picture: String, pictureDescription: String, action: Action, guide: String,
                section: String? = nil) {
        self.id = id
        self.version = version
        self.platforms = platforms
        self.title = title
        self.text = text
        self.picture = picture
        self.pictureDescription = pictureDescription
        self.action = action
        self.guide = guide
        self.section = section
    }

    /// Where the guide tells more, from its root.
    public var guidePath: String { "/guides/\(guide)/" + (section.map { "#" + $0 } ?? "") }

    /// Everything the notice has told, a release at a time.
    ///
    /// A release with something new for the people who use Fillet needs an entry here, with its
    /// version from `App/project.yml`; a release with only fixes needs none. Then the notice shows by
    /// itself, once, to everyone who comes from an older version. The rest of an entry:
    ///
    /// - **Picture**: a render of one of our own parts. `Tests/FilletAgentTests/WhatsNewPictures.swift`
    ///   makes the light and the dark one; they go in `App/Resources/Assets.xcassets/WhatsNew`.
    /// - **Try it**: an example design in `App/Resources/Examples`, or a new `Action`.
    ///
    /// The tests check that the picture, the example and the page of the guide are there. To see the
    /// notice before the version is bumped, see "What's new" in the README.
    public static let all: [WhatsNewItem] = [
        WhatsNewItem(
            id: "braces", version: Version("0.12.0")!,
            title: "Braces for parts that fall over",
            text: "The print check now warns when a tall, thin part may tip over while it prints. Supports can lean braces against it, in a frame made to snap off by hand. That is calculated, not tried in a print yet.",
            picture: "braces",
            pictureDescription: "A toy castle gate on two thin legs, with green braces against both sides of each leg.",
            action: .openExample("Castle gate with braces"), guide: "supports", section: "my-print-keeps-falling-over"),
        WhatsNewItem(
            id: "supports", version: Version("0.11.0")!,
            title: "Snap-off supports",
            text: "The new Supports tool stands thin fins under the overhangs of a part. Print it with them, then snap them off by hand.",
            picture: "supports",
            pictureDescription: "A wall hook with green fins under its arm and pegs.",
            action: .openExample("Wall hook with fins"), guide: "supports"),
        WhatsNewItem(
            id: "fillet-command", version: Version("0.11.0")!, platforms: [.mac],
            title: "Design from Terminal",
            text: "The fillet command builds parts from a script, or lets Claude Code and other AI agents do it. Copy the setup command, paste it into Terminal and press Return.",
            picture: "fillet-command",
            pictureDescription: "A Terminal window with the commands fillet setup and fillet run, next to the coat hook they made.",
            action: .copySetupCommand, guide: "agents-mcp"),
    ]
}
