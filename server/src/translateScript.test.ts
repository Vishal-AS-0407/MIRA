import { test } from 'node:test';
import assert from 'node:assert/strict';
import { inTargetScript } from './ai.js';

test('translations must be in the target script (Latin trade terms allowed)', () => {
  assert.equal(inTargetScript('దయచేసి గురువారం లోపు 19132 పీసెస్ ప్యాక్ చేయండి', 'te'), true);
  assert.equal(inTargetScript('GST బిల్లు తర్వాత XL లాట్ పంపండి', 'te'), true);
  // Tamil when Telugu was asked for (seen in production).
  assert.equal(inTargetScript('வியாழக்கிழமைக்குள் 19132 பீஸ் அனுப்புங்கள்', 'te'), false);
  // Kannada with Hebrew / Cyrillic / Armenian letters mixed in (seen on the dev server).
  assert.equal(inTargetScript('ದಯವಿಟ್ಟು ಗುರುವಾರದ ಒಳಗೆ 19132 ತುಕಡותтів՞ե', 'kn'), false);
  assert.equal(inTargetScript('कृपया 19132 पीस गुरुवार तक भेजें', 'mr'), true);
  assert.equal(inTargetScript("I'll send 105 pieces tomorrow morning.", 'en'), true);
  assert.equal(inTargetScript('நாளை காலை', 'en'), false);
  assert.equal(inTargetScript('anything', 'xx'), true);
});
