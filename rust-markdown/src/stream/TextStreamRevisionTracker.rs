use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

/// Stores the portable content and savepoints of one revisable text stream.
#[derive(Debug, Clone, Default, Eq, PartialEq, Serialize, Deserialize)]
pub struct TextStreamRevisionState {
    pub content: String,
    pub savepoints: BTreeMap<String, usize>,
}

#[derive(Debug, Clone, Default)]
pub struct TextStreamRevisionTracker {
    content_buffer: String,
    savepoints: BTreeMap<String, usize>,
}

impl TextStreamRevisionTracker {
    /// Creates a revision tracker with optional initial content.
    pub fn new(initial_content: impl Into<String>) -> Self {
        Self {
            content_buffer: initial_content.into(),
            savepoints: BTreeMap::new(),
        }
    }

    /// Borrows the currently accumulated content without cloning it.
    pub fn current_content(&self) -> &str {
        &self.content_buffer
    }

    /// Restores a revision tracker from one portable stream cursor.
    pub fn from_state(state: TextStreamRevisionState) -> Self {
        Self {
            content_buffer: state.content,
            savepoints: state.savepoints,
        }
    }

    /// Captures the current content and savepoints for route-transparent resumption.
    pub fn state(&self) -> TextStreamRevisionState {
        TextStreamRevisionState {
            content: self.content_buffer.clone(),
            savepoints: self.savepoints.clone(),
        }
    }

    /// Appends one streamed chunk and borrows the updated content.
    pub fn append(&mut self, chunk: &str) -> &str {
        self.content_buffer.push_str(chunk);
        &self.content_buffer
    }

    /// Records the current UTF-8 byte boundary for a later destructive rollback.
    pub fn savepoint(&mut self, id: &str) {
        self.savepoints
            .insert(id.to_string(), self.content_buffer.len());
    }

    /// Truncates content to a savepoint and borrows the resulting content.
    pub fn rollback(&mut self, id: &str) -> Option<&str> {
        let position = self.savepoints.get(id).copied()?;
        self.content_buffer.truncate(position);
        self.savepoints.retain(|_, saved| *saved <= position);
        Some(&self.content_buffer)
    }

    /// Replaces the accumulated content and clears savepoints from the old text.
    pub fn replace(&mut self, content: &str) {
        self.content_buffer.clear();
        self.content_buffer.push_str(content);
        self.savepoints.clear();
    }
}

