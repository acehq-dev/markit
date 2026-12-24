import assert from 'node:assert/strict';
import { test } from 'node:test';
import { continues, give, keeps, send } from '../src/answer.ts';

/** What a native view holds after everything it was sent. */
function native(markdown: string, finished: boolean) {
  const given = give(markdown, finished);
  const view = { text: given.markdown, finished: given.finished, calls: 0 };
  return {
    given,
    view,
    show(next: string, done: boolean) {
      send(given, next, done, (name, text, last) => {
        assert.equal(name, given.name);
        view.text += text;
        view.finished = last;
        view.calls += 1;
        return true;
      });
    },
  };
}

test('an answer that streams in reaches the native view whole, each part once', () => {
  const answer = 'Hello 😀 **bold**\n\n- one\n- two';
  const { view, show } = native('', false);
  for (let end = 1; end <= answer.length; end += 3) show(answer.slice(0, end), false);
  show(answer, true);
  assert.deepEqual({ text: view.text, finished: view.finished }, { text: answer, finished: true });
});

test('drawing again without new text sends nothing', () => {
  const { view, show } = native('Same', false);
  show('Same', false);
  show('Same', false);
  assert.equal(view.calls, 0);
});

test('finishing without new text is still sent, and so is growing after that', () => {
  const { view, show } = native('Text', false);
  show('Text', true);
  assert.equal(view.finished, true);
  show('Text and more', true);
  assert.equal(view.text, 'Text and more');
});

test('only text that starts with all that was sent continues an answer', () => {
  const { given, show } = native('One', false);
  show('One two', false);
  assert.equal(continues(given, 'One two'), true);
  assert.equal(continues(given, 'One two three'), true);
  assert.equal(continues(given, 'One'), false);
  assert.equal(continues(given, 'One twx'), false);
  assert.equal(continues(given, 'Two one, longer'), false);
});

test('a render with older text leaves an answer that was followed since alone', () => {
  const { given, view, show } = native('One', false);
  show('One two three', false);
  assert.equal(keeps(given, 'One two', true), true);
  show('One two', false);
  show('One two three four', false);
  assert.equal(view.text, 'One two three four');
  assert.equal(keeps(given, 'One two', false), false);
  assert.equal(keeps(given, 'Another', true), false);
});

test('an answer that started over while followed stays until a render brings new text', () => {
  const given = give('Rewritten', false, 'First words');
  assert.equal(keeps(given, 'First words', true), true);
  assert.equal(keeps(given, 'Rewritten and more', true), true);
  assert.equal(keeps(given, 'Something else', true), false);
});

test('two answers with the same text are told apart', () => {
  assert.notEqual(give('Same', true).name, give('Same', true).name);
});
