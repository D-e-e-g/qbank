#if DEBUG
import Foundation

/// Invented hot spot questions for the fake server and the phone's own bank: a line drawing of a face
/// made for these tests, one question that asks for one place and one that asks for two.
nonisolated enum FakeHotspotQuestions {
    /// The two-question set the `hotspot` scenario puts in Weeks 1-3.
    static let setID = "face-v1"

    /// A face, front view, drawn for these tests: 300 by 300, the left of the picture at x 0 and its top at y 0.
    static let face = """
        <svg xmlns="http://www.w3.org/2000/svg" width="300" height="300" viewBox="0 0 300 300">\
        <rect width="300" height="300" fill="#fff"/>\
        <g fill="none" stroke="#2A2825" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">\
        <path d="M122 232v28q0 11-18 16c-30 8-46 14-54 24M178 232v28q0 11 18 16c30 8 46 14 54 24"/>\
        <ellipse cx="150" cy="148" rx="70" ry="94" fill="#fff"/>\
        <path d="M81 138q-15-2-13 18 2 18 15 14M219 138q15-2 13 18-2 18-15 14"/>\
        <path d="M82 128Q76 50 150 46q74 4 68 82-10-50-68-54-58 4-68 54Z" fill="#CFC9BD"/>\
        <path d="M110 132q12-7 24-2M166 130q12-5 24 2" stroke-width="3"/>\
        <ellipse cx="122" cy="146" rx="10" ry="5.5"/><ellipse cx="178" cy="146" rx="10" ry="5.5"/>\
        <path d="M150 150l-6 32q6 5 13 0"/><path d="M130 208q20 12 40 0"/></g>\
        <circle cx="122" cy="146" r="3" fill="#2A2825"/><circle cx="178" cy="146" r="3" fill="#2A2825"/></svg>
        """

    static var templates: [[String: Any]] { [forehead, temples] }

    /// One place: the middle of the forehead, an oval.
    static var forehead: [String: Any] {
        [
            "type": "hotspot",
            "topic": "Head and neck assessment",
            "cj": "Take action",
            "stem": "The nurse is taking a client's temperature with a forehead thermometer.",
            "ask": "Tap the place where the thermometer goes first.",
            "rationale": "The reading comes from the artery under the forehead skin, so the scan begins there, not on the cheek.",
            "takeaway": "Forehead thermometer: middle of the forehead first.",
            "body": [
                "picture": ["svg": face, "alt": "Line drawing of a face, front view", "credit": "Drawn for this set"],
                "spots": [
                    [
                        "label": "Center of the forehead",
                        "areas": [["shape": "ellipse", "x": 0.5, "y": 0.3533, "rx": 0.14, "ry": 0.0533]],
                        "why": "The thermometer starts flat on the middle of the forehead and is slid toward the hairline.",
                    ]
                ],
            ],
            "terms": [],
        ]
    }

    /// Two places, one on each side: a mark on each temple finds both.
    static var temples: [String: Any] {
        [
            "type": "hotspot",
            "topic": "Head and neck assessment",
            "cj": "Recognize cues",
            "stem": "The nurse is checking the pulses of the head.",
            "ask": "Tap the two places where the nurse can feel the temporal pulse.",
            "rationale": "The temporal artery runs over each temple, in front of the ear, where it lies close to the skin.",
            "takeaway": "The temporal pulse is on the temple, on both sides.",
            "body": [
                "picture": ["svg": face, "alt": "Line drawing of a face, front view"],
                "spots": [
                    [
                        "label": "Temple, left of the picture",
                        "areas": [["shape": "ellipse", "x": 0.3233, "y": 0.4367, "rx": 0.05, "ry": 0.0567]],
                        "why": "The temporal artery runs over the temple, in front of the ear.",
                    ],
                    [
                        "label": "Temple, right of the picture",
                        "areas": [["shape": "rect", "x": 0.6267, "y": 0.38, "w": 0.1, "h": 0.1133]],
                        "why": "The same artery on the other side of the head.",
                    ],
                ],
            ],
            "terms": [],
        ]
    }
}
#endif
