from pathlib import Path

root = Path(__file__).resolve().parents[1]
messages = (root / "ReTik/DouyinMessages.swift").read_text()
cell = (root / "ReTik/DYConversationCell.swift").read_text()
header = (root / "ReTik/DYChatHeader.swift").read_text()

assert "frame(height: messageTopInset + Self.messageToolbarContentClearance)" not in messages
assert "frame(height: messageTopInset)" in messages
assert "@Namespace private var conversationAvatarTransition" in messages
assert 'transitionID: "conversation-avatar-\\(row.id)"' in messages
assert "withAnimation(.snappy(duration: 0.32, extraBounce: 0.12)) { navigation.openChat(row.id, from: nil) }" in messages
assert "matchedGeometryEffect(id: id, in: namespace" in cell
assert "matchedGeometryEffect(id: id, in: namespace" in header
assert "transitionIsSource: false" in messages
print("PASS message header spacing and shared avatar spring transition")
