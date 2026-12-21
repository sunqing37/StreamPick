browser.runtime.onMessage.addListener((message, sender) => {
  if (sender.url !== browser.runtime.getURL("popup.html")) return;
  return browser.runtime.sendNativeMessage("io.streampick.mac", message);
});
