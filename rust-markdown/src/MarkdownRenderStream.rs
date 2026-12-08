#![allow(non_snake_case)]

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

use crate::streamnative::MarkdownInlineStream::{InlineKind, InlineToken, MarkdownInlineStream};
use crate::streamnative::NativeMarkdownSplitter::{
    MarkdownProcessorType, MarkdownSession, NativeMarkdownSplitter, Segment,
};
use crate::streamnative::NativeXmlSplitter::{NativeXmlSplitter, XmlNode, XmlOpeningTag};
use crate::ChatMarkupRegex::ChatMarkupRegex;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MarkdownStreamEvent {
    pub chatId: String,
    #[serde(rename = "type")]
    pub eventType: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blockId: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub inlineId: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parentBlockId: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub nodeType: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub headerLevel: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub xml: Option<MarkdownXmlStreamEvent>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MarkdownXmlChildStreamEvent {
    pub index: usize,
    pub tagName: Option<String>,
    pub attributes: Option<HashMap<String, String>>,
    pub bodyChunk: Option<String>,
    pub isClosed: Option<bool>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MarkdownXmlStreamEvent {
    pub tagName: Option<String>,
    pub attributes: Option<HashMap<String, String>>,
    pub bodyChunk: Option<String>,
    pub children: Vec<MarkdownXmlChildStreamEvent>,
    pub isClosed: Option<bool>,
}

pub struct MarkdownRenderEventStream {
    chatId: String,
    parentBlockId: Option<u64>,
    block: MarkdownGroupSession,
    nextBlockId: u64,
    activeBlock: Option<ActiveBlock>,
}

struct ActiveBlock {
    id: u64,
    inline: Option<MarkdownInlineStream>,
    prefix: Option<BlockPrefix>,
    styleIds: Vec<(u64, InlineKind)>,
    xml: Option<XmlBlockMetadata>,
    xmlMarkdown: Option<Box<MarkdownRenderEventStream>>,
    nextInlineId: u64,
    activeInline: Option<ActiveInline>,
}

struct XmlBlockMetadata {
    raw: String,
    opening: Option<XmlOpeningTag>,
    isClosed: bool,
    emittedBodyEnd: usize,
}

impl XmlBlockMetadata {
    /// Creates metadata storage for one XML markdown block.
    fn new() -> Self {
        Self {
            raw: String::new(),
            opening: None,
            isClosed: false,
            emittedBodyEnd: 0,
        }
    }

    /// Appends one already-delimited XML block chunk from the Markdown stream.
    fn append(&mut self, chunk: &str) {
        self.raw.push_str(chunk);
        if self.opening.is_none() {
            self.opening = NativeXmlSplitter::parse_opening_tag(&self.raw);
        }
    }

    /// Emits only the outer node's body, preserving every nested tag verbatim.
    /// A possible outer closing-tag suffix stays buffered until it is resolved.
    fn takeBodyChunk(&mut self) -> String {
        let Some(opening) = self.opening.as_ref() else {
            return String::new();
        };
        let closing = format!("</{}>", opening.tag_name);
        let body = &self.raw[opening.end..];
        let withheld = (1..=closing.len())
            .rev()
            .find(|&length| body.as_bytes().ends_with(&closing.as_bytes()[..length]))
            .unwrap_or(0);
        let end = self.raw.len() - withheld;
        let start = self.emittedBodyEnd.max(opening.end);
        if end <= start {
            return String::new();
        }
        self.emittedBodyEnd = end;
        self.raw[start..end].to_string()
    }

    /// Marks the XML block closed at the boundary emitted by StreamXmlPlugin.
    fn close(&mut self) {
        self.isClosed = true;
    }

    /// Converts the accumulated XML metadata into a transport event.
    fn event(&self) -> MarkdownXmlStreamEvent {
        if self.isClosed {
            if let Some(node) = NativeXmlSplitter::parse_complete_node(&self.raw) {
                return xmlEventFromNode(node);
            }
            // A stream boundary is not proof of well-formed XML. Keep the
            // existing XML node in its incomplete state instead of panicking.
        }
        MarkdownXmlStreamEvent {
            tagName: self
                .opening
                .as_ref()
                .map(|opening| opening.tag_name.clone())
                .or_else(|| ChatMarkupRegex::extract_opening_tag_name(&self.raw)),
            attributes: self
                .opening
                .as_ref()
                .map(|opening| opening.attributes.clone()),
            bodyChunk: None,
            children: Vec::new(),
            isClosed: Some(false),
        }
    }
}

/// Converts one fully parsed XML node into its renderer event representation.
fn xmlEventFromNode(node: XmlNode) -> MarkdownXmlStreamEvent {
    MarkdownXmlStreamEvent {
        tagName: Some(node.tag_name),
        attributes: Some(node.attributes),
        bodyChunk: Some(node.body),
        children: node
            .children
            .into_iter()
            .enumerate()
            .map(|(index, child)| MarkdownXmlChildStreamEvent {
                index,
                tagName: Some(child.tag_name),
                attributes: Some(child.attributes),
                bodyChunk: Some(child.body),
                isClosed: Some(true),
            })
            .collect(),
        isClosed: Some(true),
    }
}

struct ActiveInline {
    id: u64,
    nodeType: Option<MarkdownProcessorType>,
}

struct MarkdownGroupSession {
    session: MarkdownSession,
    content: String,
    charByteOffsets: Vec<usize>,
    activeType: Option<Option<MarkdownProcessorType>>,
}

impl MarkdownStreamEvent {
    /// Nested surfaces complete independently; only this event closes transport.
    pub fn isRootCompletion(&self) -> bool {
        self.eventType == "completed" && self.parentBlockId.is_none()
    }

    /// Creates the boundary event that starts one self-contained Markdown snapshot.
    pub fn reset(chatId: String, parentBlockId: Option<u64>) -> Self {
        Self {
            chatId,
            eventType: "reset".to_string(),
            value: None,
            id: None,
            blockId: None,
            inlineId: None,
            parentBlockId,
            nodeType: None,
            headerLevel: None,
            xml: None,
        }
    }

    /// Creates one named renderer savepoint event.
    pub fn savepoint(chatId: String, id: String) -> Self {
        Self {
            chatId,
            eventType: "savepoint".to_string(),
            value: None,
            id: Some(id),
            blockId: None,
            inlineId: None,
            parentBlockId: None,
            nodeType: None,
            headerLevel: None,
            xml: None,
        }
    }

    /// Creates one named renderer rollback event.
    pub fn rollback(chatId: String, id: String) -> Self {
        Self {
            chatId,
            eventType: "rollback".to_string(),
            value: None,
            id: Some(id),
            blockId: None,
            inlineId: None,
            parentBlockId: None,
            nodeType: None,
            headerLevel: None,
            xml: None,
        }
    }
}

impl MarkdownRenderEventStream {
    pub fn new(chatId: String) -> Self {
        Self {
            chatId,
            parentBlockId: None,
            block: MarkdownGroupSession::block(),
            nextBlockId: 0,
            activeBlock: None,
        }
    }

    /// Creates a nested stream that continues the entire tree's block ID sequence.
    fn child(chatId: String, parentBlockId: u64, nextBlockId: u64) -> Self {
        Self {
            chatId,
            parentBlockId: Some(parentBlockId),
            block: MarkdownGroupSession::block(),
            nextBlockId,
            activeBlock: None,
        }
    }

    pub fn fromContent(content: String) -> Vec<MarkdownStreamEvent> {
        let mut stream = Self::new(String::new());
        let mut events = stream.pushChunk(&content);
        events.extend(stream.finish());
        events
    }

    /// Starts a self-contained snapshot and retains its parser state for later chunks.
    pub fn beginSnapshot(&mut self, content: &str) -> Vec<MarkdownStreamEvent> {
        self.resetParser();
        let mut events = vec![MarkdownStreamEvent::reset(
            self.chatId.clone(),
            self.parentBlockId,
        )];
        if !content.is_empty() {
            events.extend(self.pushChunk(content));
        }
        events
    }

    /// Restores the parser state for the exact content retained after a rollback.
    pub fn restoreContent(&mut self, content: &str) {
        self.resetParser();
        let _ = self.pushChunk(content);
    }

    /// Resets parser sessions while preserving this stream's identity and nesting.
    fn resetParser(&mut self) {
        let chatId = self.chatId.clone();
        let parentBlockId = self.parentBlockId;
        *self = Self::new(chatId);
        self.parentBlockId = parentBlockId;
    }

    pub fn pushChunk(&mut self, chunk: &str) -> Vec<MarkdownStreamEvent> {
        let mut events = vec![MarkdownStreamEvent {
            chatId: self.chatId.clone(),
            eventType: "chunk".to_string(),
            value: Some(chunk.to_string()),
            id: None,
            blockId: None,
            inlineId: None,
            parentBlockId: self.parentBlockId,
            nodeType: None,
            headerLevel: None,
            xml: None,
        }];

        let segments = self.block.push(chunk);
        events.extend(self.applySegments(segments));
        events
    }

    fn applySegments(&mut self, segments: Vec<Segment>) -> Vec<MarkdownStreamEvent> {
        let mut events = Vec::new();
        for segment in segments {
            if segment.r#type < 0 {
                events.extend(self.finishInline());
                if let Some(activeBlock) = self.activeBlock.as_mut() {
                    if let Some(xml) = activeBlock.xml.as_mut() {
                        xml.close();
                        events.push(MarkdownStreamEvent {
                            chatId: self.chatId.clone(),
                            eventType: "markdownBlockEnd".to_string(),
                            value: None,
                            id: None,
                            blockId: Some(activeBlock.id),
                            inlineId: None,
                            parentBlockId: self.parentBlockId,
                            nodeType: Some("XmlBlock".to_string()),
                            headerLevel: None,
                            xml: Some(xml.event()),
                        });
                    }
                    if let Some(child) = activeBlock.xmlMarkdown.as_mut() {
                        events.extend(child.finish());
                        self.nextBlockId = child.nextBlockId;
                    }
                }
                self.block.activeType = None;
                self.activeBlock = None;
                continue;
            }
            let nodeType = markdownTypeFromSegment(&segment);
            let nodeContent = markdownSegmentContent(&self.block, &segment, nodeType);
            if nodeContent.is_empty() {
                continue;
            }

            if self.block.activeType != Some(nodeType) {
                events.extend(self.finishInline());
                self.nextBlockId += 1;
                self.block.activeType = Some(nodeType);
                self.activeBlock = Some(ActiveBlock {
                    id: self.nextBlockId,
                    inline: if isInlineContainer(nodeType) {
                        Some(MarkdownInlineStream::default())
                    } else {
                        None
                    },
                    prefix: BlockPrefix::new(nodeType),
                    styleIds: Vec::new(),
                    xml: if nodeType == Some(MarkdownProcessorType::XmlBlock) {
                        Some(XmlBlockMetadata::new())
                    } else {
                        None
                    },
                    xmlMarkdown: None,
                    nextInlineId: 0,
                    activeInline: None,
                });
                let xml = self
                    .activeBlock
                    .as_ref()
                    .and_then(|block| block.xml.as_ref().map(XmlBlockMetadata::event));
                events.push(MarkdownStreamEvent {
                    chatId: self.chatId.clone(),
                    eventType: "markdownBlockStart".to_string(),
                    value: None,
                    id: None,
                    blockId: Some(self.nextBlockId),
                    inlineId: None,
                    parentBlockId: self.parentBlockId,
                    nodeType: markdownTypeLabel(nodeType).map(ToString::to_string),
                    headerLevel: headerLevel(nodeType, &nodeContent),
                    xml,
                });
            }

            if nodeType == Some(MarkdownProcessorType::BlockQuote) {
                let block = self.activeBlock.as_mut().expect("active quote block");
                if block.xmlMarkdown.is_none() {
                    block.xmlMarkdown = Some(Box::new(Self::child(
                        self.chatId.clone(),
                        block.id,
                        self.nextBlockId,
                    )));
                }
                events.push(inlineEvent(
                    &self.chatId,
                    self.parentBlockId,
                    block.id,
                    None,
                    "markdownBlockChunk",
                    nodeType,
                    Some(nodeContent.clone()),
                ));
                let child = block.xmlMarkdown.as_mut().unwrap();
                events.extend(child.pushChunk(&nodeContent));
                self.nextBlockId = child.nextBlockId;
            } else if isInlineContainer(nodeType) {
                events.extend(self.inlineChunk(nodeContent));
            } else if let Some(blockId) = self.activeBlock.as_ref().map(|block| block.id) {
                let xml = if nodeType == Some(MarkdownProcessorType::XmlBlock) {
                    let block = self.activeBlock.as_mut().expect("active XML block");
                    let xml = block.xml.as_mut().expect("XML block metadata");
                    xml.append(&nodeContent);
                    let metadata = xml.event();
                    if matches!(
                        metadata.tagName.as_deref(),
                        Some("think") | Some("thinking")
                    ) {
                        if block.xmlMarkdown.is_none() {
                            block.xmlMarkdown = Some(Box::new(MarkdownRenderEventStream::child(
                                self.chatId.clone(),
                                block.id,
                                self.nextBlockId,
                            )));
                        }
                        let bodyChunk = xml.takeBodyChunk();
                        if let Some(child) = block.xmlMarkdown.as_mut() {
                            if !bodyChunk.is_empty() {
                                events.extend(child.pushChunk(&bodyChunk));
                                // Flattened child events must never reuse another level's block IDs.
                                self.nextBlockId = child.nextBlockId;
                            }
                        }
                    }
                    Some(metadata)
                } else {
                    None
                };
                events.push(MarkdownStreamEvent {
                    chatId: self.chatId.clone(),
                    eventType: "markdownBlockChunk".to_string(),
                    value: Some(nodeContent.clone()),
                    id: None,
                    blockId: Some(blockId),
                    inlineId: None,
                    parentBlockId: self.parentBlockId,
                    nodeType: markdownTypeLabel(nodeType).map(ToString::to_string),
                    headerLevel: None,
                    xml,
                });
            }
        }

        events
    }

    fn completed(&self) -> MarkdownStreamEvent {
        MarkdownStreamEvent {
            chatId: self.chatId.clone(),
            eventType: "completed".to_string(),
            value: None,
            id: None,
            blockId: None,
            inlineId: None,
            parentBlockId: self.parentBlockId,
            nodeType: None,
            headerLevel: None,
            xml: None,
        }
    }

    /// Finishes pending syntax before publishing the terminal event.
    pub fn finish(&mut self) -> Vec<MarkdownStreamEvent> {
        let segments = self.block.session.finish();
        let mut events = self.applySegments(segments);
        events.extend(self.finishInline());
        if let Some(child) = self
            .activeBlock
            .as_mut()
            .and_then(|block| block.xmlMarkdown.as_mut())
        {
            events.extend(child.finish());
            self.nextBlockId = child.nextBlockId;
        }
        events.push(self.completed());
        events
    }

    fn inlineChunk(&mut self, content: String) -> Vec<MarkdownStreamEvent> {
        let Some(block) = self.activeBlock.as_mut() else {
            return Vec::new();
        };
        let mut events = Vec::new();
        let content = if let Some(prefix) = block.prefix.as_mut() {
            let (sourcePrefix, body) = prefix.push(&content);
            if let Some(sourcePrefix) = sourcePrefix {
                events.push(inlineEvent(
                    &self.chatId,
                    self.parentBlockId,
                    block.id,
                    None,
                    "markdownBlockPrefix",
                    None,
                    Some(sourcePrefix),
                ));
            }
            body
        } else {
            content
        };
        let tokens = block
            .inline
            .as_mut()
            .map(|inline| inline.push(&content))
            .unwrap_or_default();
        appendInlineTokens(&self.chatId, self.parentBlockId, block, tokens, &mut events);
        events
    }

    fn finishInline(&mut self) -> Vec<MarkdownStreamEvent> {
        let Some(block) = self.activeBlock.as_mut() else {
            return Vec::new();
        };
        let mut events = Vec::new();
        if let Some(prefix) = block.prefix.as_mut() {
            if prefix.kind == MarkdownProcessorType::FootnoteDefinition && !prefix.done {
                let label = prefix
                    .raw
                    .trim()
                    .strip_prefix("[^")
                    .and_then(|raw| raw.strip_suffix("]:"));
                if let Some(label) = label {
                    events.push(inlineEvent(
                        &self.chatId,
                        self.parentBlockId,
                        block.id,
                        None,
                        "markdownBlockPrefix",
                        None,
                        Some(label.to_string()),
                    ));
                }
            }
        }
        let tokens = block
            .inline
            .as_mut()
            .map(MarkdownInlineStream::finish)
            .unwrap_or_default();
        appendInlineTokens(&self.chatId, self.parentBlockId, block, tokens, &mut events);
        events
    }
}

fn inlineEvent(
    chatId: &str,
    parentBlockId: Option<u64>,
    blockId: u64,
    inlineId: Option<u64>,
    eventType: &str,
    nodeType: Option<MarkdownProcessorType>,
    value: Option<String>,
) -> MarkdownStreamEvent {
    MarkdownStreamEvent {
        chatId: chatId.to_string(),
        parentBlockId,
        blockId: Some(blockId),
        inlineId,
        eventType: eventType.to_string(),
        nodeType: markdownTypeLabel(nodeType).map(str::to_string),
        value,
        id: None,
        headerLevel: None,
        xml: None,
    }
}

fn inlineType(kind: InlineKind) -> Option<MarkdownProcessorType> {
    if kind == InlineKind::Text {
        None
    } else {
        Some(kind.processor_type())
    }
}

fn appendInlineTokens(
    chatId: &str,
    parent: Option<u64>,
    block: &mut ActiveBlock,
    tokens: Vec<InlineToken>,
    events: &mut Vec<MarkdownStreamEvent>,
) {
    for token in tokens {
        match token {
            InlineToken::Open(kind, parameter) => {
                block.activeInline = None;
                block.nextInlineId += 1;
                block.styleIds.push((block.nextInlineId, kind));
                events.push(inlineEvent(
                    chatId,
                    parent,
                    block.id,
                    Some(block.nextInlineId),
                    "markdownInlineStyleStart",
                    inlineType(kind),
                    parameter,
                ));
            }
            InlineToken::Close => {
                block.activeInline = None;
                if let Some((id, kind)) = block.styleIds.pop() {
                    events.push(inlineEvent(
                        chatId,
                        parent,
                        block.id,
                        Some(id),
                        "markdownInlineStyleEnd",
                        inlineType(kind),
                        None,
                    ));
                }
            }
            InlineToken::Text(kind, text) => {
                let nodeType = inlineType(kind);
                if block
                    .activeInline
                    .as_ref()
                    .is_none_or(|inline| inline.nodeType != nodeType)
                {
                    block.nextInlineId += 1;
                    block.activeInline = Some(ActiveInline {
                        id: block.nextInlineId,
                        nodeType,
                    });
                    events.push(inlineEvent(
                        chatId,
                        parent,
                        block.id,
                        Some(block.nextInlineId),
                        "markdownInlineStart",
                        nodeType,
                        None,
                    ));
                }
                let id = block.activeInline.as_ref().unwrap().id;
                events.push(inlineEvent(
                    chatId,
                    parent,
                    block.id,
                    Some(id),
                    "markdownInlineChunk",
                    nodeType,
                    Some(text),
                ));
            }
        }
    }
}

/// One prefix scanner per heading/list block. Prefixes can straddle transport
/// chunks; the body is sent to the inline machine only after the prefix ends.
enum PrefixPhase {
    Indent,
    Marker,
    Padding,
}

struct BlockPrefix {
    kind: MarkdownProcessorType,
    raw: String,
    done: bool,
    phase: PrefixPhase,
}
impl BlockPrefix {
    fn new(kind: Option<MarkdownProcessorType>) -> Option<Self> {
        kind.filter(|kind| {
            matches!(
                kind,
                MarkdownProcessorType::Header
                    | MarkdownProcessorType::OrderedList
                    | MarkdownProcessorType::UnorderedList
                    | MarkdownProcessorType::FootnoteDefinition
            )
        })
        .map(|kind| Self {
            kind,
            raw: String::new(),
            done: false,
            phase: PrefixPhase::Indent,
        })
    }
    fn push(&mut self, content: &str) -> (Option<String>, String) {
        if self.done {
            return (None, content.to_string());
        }
        let mut end = 0;
        for (index, ch) in content.char_indices() {
            let whitespace = ch == ' ' || ch == '\t';
            let prefix = match self.phase {
                _ if self.kind == MarkdownProcessorType::FootnoteDefinition => match self.phase {
                    PrefixPhase::Indent => {
                        if ch == ']' {
                            self.phase = PrefixPhase::Marker;
                        }
                        true
                    }
                    PrefixPhase::Marker => {
                        self.phase = PrefixPhase::Padding;
                        true
                    }
                    PrefixPhase::Padding => whitespace,
                },
                PrefixPhase::Indent if whitespace => true,
                PrefixPhase::Indent => {
                    self.phase = if self.kind == MarkdownProcessorType::UnorderedList {
                        PrefixPhase::Padding
                    } else {
                        PrefixPhase::Marker
                    };
                    match self.kind {
                        MarkdownProcessorType::Header => ch == '#',
                        MarkdownProcessorType::OrderedList => ch.is_ascii_digit(),
                        MarkdownProcessorType::UnorderedList => matches!(ch, '-' | '+' | '*'),
                        _ => false,
                    }
                }
                PrefixPhase::Marker if whitespace => {
                    self.phase = PrefixPhase::Padding;
                    true
                }
                PrefixPhase::Marker if self.kind == MarkdownProcessorType::Header => ch == '#',
                PrefixPhase::Marker if ch == '.' || ch == ')' => {
                    self.phase = PrefixPhase::Padding;
                    true
                }
                PrefixPhase::Marker => ch.is_ascii_digit(),
                PrefixPhase::Padding if whitespace => {
                    self.phase = PrefixPhase::Padding;
                    true
                }
                _ => false,
            };
            if !prefix {
                self.done = true;
                return (
                    Some(if self.kind == MarkdownProcessorType::FootnoteDefinition {
                        self.raw
                            .trim()
                            .strip_prefix("[^")
                            .and_then(|raw| raw.strip_suffix("]:"))
                            .unwrap_or_default()
                            .to_string()
                    } else {
                        std::mem::take(&mut self.raw)
                    }),
                    content[index..].to_string(),
                );
            }
            self.raw.push(ch);
            end = index + ch.len_utf8();
        }
        (None, content[end..].to_string())
    }
}

impl MarkdownGroupSession {
    /// Creates a block parser with a byte boundary for the empty input.
    fn block() -> Self {
        Self {
            session: NativeMarkdownSplitter::create_block_session(),
            content: String::new(),
            charByteOffsets: vec![0],
            activeType: None,
        }
    }

    /// Appends input and indexes new character boundaries for constant-time slicing.
    fn push(&mut self, chunk: &str) -> Vec<Segment> {
        let baseByteOffset = self.content.len();
        self.content.push_str(chunk);
        self.charByteOffsets.extend(
            chunk
                .char_indices()
                .map(|(offset, ch)| baseByteOffset + offset + ch.len_utf8()),
        );
        self.session.push(chunk)
    }
}

fn markdownTypeFromSegment(segment: &Segment) -> Option<MarkdownProcessorType> {
    let nodeType = match segment.r#type {
        0 => MarkdownProcessorType::Header,
        1 => MarkdownProcessorType::BlockQuote,
        2 => MarkdownProcessorType::CodeBlock,
        3 => MarkdownProcessorType::OrderedList,
        4 => MarkdownProcessorType::UnorderedList,
        5 => MarkdownProcessorType::HorizontalRule,
        6 => MarkdownProcessorType::BlockLatex,
        7 => MarkdownProcessorType::Table,
        8 => MarkdownProcessorType::XmlBlock,
        9 => MarkdownProcessorType::Bold,
        10 => MarkdownProcessorType::Italic,
        11 => MarkdownProcessorType::InlineCode,
        12 => MarkdownProcessorType::Link,
        13 => MarkdownProcessorType::Image,
        14 => MarkdownProcessorType::Strikethrough,
        15 => MarkdownProcessorType::Underline,
        16 => MarkdownProcessorType::InlineLatex,
        18 => MarkdownProcessorType::HtmlBreak,
        19 => MarkdownProcessorType::FootnoteReference,
        20 => MarkdownProcessorType::FootnoteDefinition,
        17 => return None,
        _ => unreachable!("unknown markdown processor type ordinal"),
    };
    Some(nodeType)
}

fn markdownTypeLabel(nodeType: Option<MarkdownProcessorType>) -> Option<&'static str> {
    match nodeType {
        Some(MarkdownProcessorType::Header) => Some("Header"),
        Some(MarkdownProcessorType::BlockQuote) => Some("BlockQuote"),
        Some(MarkdownProcessorType::CodeBlock) => Some("CodeBlock"),
        Some(MarkdownProcessorType::OrderedList) => Some("OrderedList"),
        Some(MarkdownProcessorType::UnorderedList) => Some("UnorderedList"),
        Some(MarkdownProcessorType::HorizontalRule) => Some("HorizontalRule"),
        Some(MarkdownProcessorType::BlockLatex) => Some("BlockLatex"),
        Some(MarkdownProcessorType::Table) => Some("Table"),
        Some(MarkdownProcessorType::XmlBlock) => Some("XmlBlock"),
        Some(MarkdownProcessorType::Bold) => Some("Bold"),
        Some(MarkdownProcessorType::Italic) => Some("Italic"),
        Some(MarkdownProcessorType::InlineCode) => Some("InlineCode"),
        Some(MarkdownProcessorType::Link) => Some("Link"),
        Some(MarkdownProcessorType::Image) => Some("Image"),
        Some(MarkdownProcessorType::Strikethrough) => Some("Strikethrough"),
        Some(MarkdownProcessorType::Underline) => Some("Underline"),
        Some(MarkdownProcessorType::InlineLatex) => Some("InlineLatex"),
        Some(MarkdownProcessorType::HtmlBreak) => Some("HtmlBreak"),
        Some(MarkdownProcessorType::FootnoteReference) => Some("FootnoteReference"),
        Some(MarkdownProcessorType::FootnoteDefinition) => Some("FootnoteDefinition"),
        Some(MarkdownProcessorType::PlainText) | None => None,
    }
}

fn headerLevel(nodeType: Option<MarkdownProcessorType>, content: &str) -> Option<usize> {
    if nodeType != Some(MarkdownProcessorType::Header) {
        return None;
    }
    let level = content.chars().take_while(|ch| *ch == '#').count();
    if (1..=6).contains(&level) {
        Some(level)
    } else {
        None
    }
}

/// Extracts a parser segment through its indexed UTF-8 character boundaries.
fn markdownSegmentContent(
    group: &MarkdownGroupSession,
    segment: &Segment,
    nodeType: Option<MarkdownProcessorType>,
) -> String {
    if nodeType == Some(MarkdownProcessorType::HtmlBreak) {
        "\n".to_string()
    } else {
        let start = group.charByteOffsets[segment.start];
        let end = group.charByteOffsets[segment.end];
        group.content[start..end].to_string()
    }
}

fn isInlineContainer(nodeType: Option<MarkdownProcessorType>) -> bool {
    !matches!(
        nodeType,
        Some(MarkdownProcessorType::CodeBlock)
            | Some(MarkdownProcessorType::Image)
            | Some(MarkdownProcessorType::BlockQuote)
            | Some(MarkdownProcessorType::BlockLatex)
            | Some(MarkdownProcessorType::Table)
            | Some(MarkdownProcessorType::XmlBlock)
    )
}

