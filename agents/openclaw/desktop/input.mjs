// Executed in the guest as its desktop user, with one complete gesture on stdin.
import {readdirSync, lstatSync} from 'node:fs';
import {
  ActionTarget, ClickButton, ClickInput, ClickPosition, CuaDriver, DragInput,
  InputDeliveryMode, PressKeyInput, ScrollBy, ScrollDirection, ScrollInput, TypeTextInput,
} from '@trycua/cua-driver';

const sockets = readdirSync('/tmp/.X11-unix').filter(name => {
  if (!/^X[0-9]+$/.test(name)) return false;
  const stat = lstatSync('/tmp/.X11-unix/' + name);
  return stat.isSocket() && stat.uid === process.getuid();
});
if (sockets.length !== 1) process.exit(1);
process.env.DISPLAY = ':' + sockets[0].slice(1);
const target = ActionTarget.Desktop.new({displayId:'primary'});
const driver = CuaDriver.create(undefined);

async function deliver(event) {
  const {kind, x, y} = event;
  const button = [ClickButton.Left, ClickButton.Middle, ClickButton.Right][event.button];
  switch (kind) {
    case 'click':
      return driver.click(ClickInput.new({target, button, count:event.count,
        position:ClickPosition.Coordinates.new({x,y}), deliveryMode:InputDeliveryMode.Foreground}));
    case 'drag':
      return driver.drag(DragInput.new({target, button, fromX:x, fromY:y, toX:event.toX, toY:event.toY}));
    case 'scroll':
      return driver.scroll(ScrollInput.new({target, x, y, direction:ScrollDirection[event.direction],
        by:ScrollBy.Line, amount:BigInt(event.amount)}));
    case 'key':
      return driver.pressKey(PressKeyInput.new({target, key:event.key, modifiers:event.modifiers}));
    case 'text':
      return driver.typeText(TypeTextInput.new({target, text:event.text}));
    default:
      throw new Error('Unsupported input');
  }
}

try {
  let input = '';
  for await (const chunk of process.stdin) input += chunk;
  const result = await deliver(JSON.parse(input));
  if (result.isError || result.error) process.exitCode = 1;
} finally {
  await driver.shutdown();
}
