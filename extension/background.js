// Clicking the toolbar icon opens the side panel (panel.html) on the right instead of a popup.
chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true }).catch(console.error);
