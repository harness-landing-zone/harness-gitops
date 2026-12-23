# Platform diagram

[platform.svg](platform.svg) is the editable source and the image embedded in
the [repository overview](../../README.md). Edit the SVG directly. Keep the
labels as text and check the rendered image at README width.

The blue arrows show the Git read, cluster bootstrap and token writes.
Green dashed arrows trace each spoke’s access to the BU1 key. The numbered
workflow puts the hub and Staging health check before optional Prod.
For credential scope and the matching Git files, see the [Platform guide](../architecture.md).
