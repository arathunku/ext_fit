# Changelog

<!-- ### Bug fixes -->
<!-- ### Enhancements -->
<!-- ### Backwards incompatible changes -->

## Unreleased

### Bug fixes

- Developer fields no longer take part in subfield resolution by field number
- `ExtFit.Processor.DebugProcessor` logs each definition and data record at debug level; before, it logged nothing

### Backwards incompatible changes

- `ExtFit.Processor.record/0` type renamed to `fit_record/0` (`record/0` shadowed the built-in type)

## 0.1.0 (2024-03-29)

Init release
