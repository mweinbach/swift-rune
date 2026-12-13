// This pipeline writes an opaque target sample without loading its old color.
flat in vec4 vFill;
out vec4 outColor;
void main() { outColor = vFill; }
